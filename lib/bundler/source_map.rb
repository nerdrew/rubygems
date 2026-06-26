# frozen_string_literal: true

module Bundler
  class SourceMap
    attr_reader :sources, :dependencies, :locked_specs

    def initialize(sources, dependencies, locked_specs)
      @sources = sources
      @dependencies = dependencies
      @locked_specs = locked_specs
    end

    def pinned_spec_names(skip = nil)
      direct_requirements.reject {|_, source| source == skip }.keys
    end

    def all_requirements(excluded_sources = [])
      requirements = direct_requirements.dup

      explicit_sources = sources.non_default_explicit_sources.reject do |source|
        excluded_sources.include?(source)
      end

      explicit_sources.each do |source|
        (source.spec_names - pinned_spec_names).each do |indirect_dependency_name|
          previous_source = requirements[indirect_dependency_name]
          if previous_source.nil?
            requirements[indirect_dependency_name] = source
          elsif same_chain?(previous_source, source)
            # A gem available from several sources in the same nesting chain is
            # not ambiguous: the innermost source wins.
            requirements[indirect_dependency_name] = innermost(previous_source, source)
          else
            msg = ["The gem '#{indirect_dependency_name}' was found in multiple relevant sources."]
            msg.concat [previous_source, source].map {|s| "  * #{s}" }.sort
            msg << "You must add this gem to the source block for the source you wish it to be installed from."
            msg = msg.join("\n")

            raise SecurityError, msg
          end
        end
      end

      # Route each source's undeclared transitive dependencies. For a nested
      # source block, they fall back up its enclosing chain (inner -> outer ->
      # default) instead of jumping straight to the default source.
      #
      # Routing a dependency to a chain can make an enclosing source fetch new
      # gems, which may introduce further undeclared dependencies (a dependency
      # of a dependency that itself lives further up the chain), so iterate to a
      # fixpoint.
      fallback_to_default = []
      seen_fallback = {}
      loop do
        progressed = false

        explicit_sources.each do |source|
          chain = source.parent && chain_for(source)

          source.unmet_deps.each do |name|
            next if requirements.key?(name)

            if chain
              chain.each do |chain_source|
                chain_source.add_dependency_names(name)
                # Force the enclosing source to fetch the newly routed name so
                # that its own transitive dependencies surface on the next pass.
                chain_source.double_check_for(-> { [name] })
              end
              requirements[name] = scoped_chain_for(source)
              progressed = true
            elsif !seen_fallback[name]
              seen_fallback[name] = true
              fallback_to_default << name
            end
          end
        end

        break unless progressed
      end

      sources.default_source.add_dependency_names(fallback_to_default - requirements.keys)

      requirements
    end

    def direct_requirements
      @direct_requirements ||= begin
        requirements = {}
        default = sources.default_source
        dependencies.each do |dep|
          dep_source = dep.source || default
          dep_source.add_dependency_names(dep.name)
          requirements[dep.name] = dep_source
        end
        requirements
      end
    end

    def locked_requirements
      @locked_requirements ||= begin
        requirements = {}
        locked_specs.each do |locked_spec|
          source = locked_spec.source
          source.add_dependency_names(locked_spec.name)
          requirements[locked_spec.name] = source
        end
        requirements
      end
    end

    private

    # The ordered fallback chain for a nested source: the source itself, then
    # each enclosing source, and finally the global default source.
    def chain_for(source)
      chain = []
      current = source
      while current
        chain << current
        current = current.parent
      end
      chain << sources.default_source unless chain.include?(sources.default_source)
      chain
    end

    def scoped_chain_for(source)
      (@scoped_chains ||= {})[source] ||= Source::ScopedChain.new(chain_for(source))
    end

    # Whether a gem already attributed to +previous+ and now also found in
    # +source+ is unambiguous because the two sources belong to the same nesting
    # chain (one encloses the other).
    def same_chain?(previous, source)
      previous_sources = previous.is_a?(Source::ScopedChain) ? previous.chain : [previous]
      previous_sources.any? {|other| related?(other, source) }
    end

    def related?(a, b)
      a == b || ancestor?(a, b) || ancestor?(b, a)
    end

    def ancestor?(source, maybe_ancestor)
      current = source
      while (current = current.parent)
        return true if current == maybe_ancestor
      end
      false
    end

    # Of two sources in the same chain, the one nested more deeply wins.
    def innermost(previous, source)
      previous_source = previous.is_a?(Source::ScopedChain) ? previous.chain.first : previous
      depth(source) > depth(previous_source) ? source : previous
    end

    def depth(source)
      count = 0
      current = source
      count += 1 while (current = current.parent)
      count
    end
  end
end
