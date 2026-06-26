# frozen_string_literal: true

module Bundler
  class Source
    # A read-only composite "source" used during resolution so that gems (and
    # their undeclared transitive dependencies) declared inside nested
    # `source`/`path`/`git` blocks resolve from the innermost source first, then
    # from each enclosing source, and finally from the global default source.
    #
    # It is built from an already-ordered list of real sources (innermost
    # first, default source last) assembled by SourceMap. It is never written
    # to a lockfile: every spec it returns carries the concrete source it was
    # actually found in, so locking pins each gem to a real source as usual.
    #
    # Modeled on Source::RubygemsAggregate, but scoped to a single nesting chain
    # and with strict innermost-wins precedence per gem name.
    class ScopedChain
      attr_reader :chain

      def initialize(chain)
        @chain = chain
      end

      def specs
        @specs ||= begin
          index = ChainIndex.new
          @chain.each {|source| index.add_source(source.specs) }
          double_check(index)
          index
        end
      end

      def identifier
        to_s
      end

      def to_s
        "the source chain (#{@chain.map(&:to_s).join(" => ")})"
      end

      private

      # Mirrors Source::RubygemsAggregate#double_check_for_index: dependencies
      # discovered while walking the chain may have versions that live only in
      # an enclosing source, so give every link a chance to fetch the full set
      # of names that turned up. Non-rubygems links (path, git) treat this as a
      # no-op.
      def double_check(index)
        names = :names
        unmet_dependency_names = lambda do
          return names unless names == :names
          new_names = @chain.map(&:dependency_names_to_double_check)
          return names = nil if new_names.compact!
          names = new_names.flatten(1)
          names.uniq!
          names
        end

        @chain.each do |source|
          source.double_check_for(unmet_dependency_names)
        end
      end

      # An Index over the chain's per-source sub-indexes that enforces
      # innermost-wins: a gem name present in an inner source is served only
      # from that source, so an enclosing source can never shadow it. A name
      # absent from every inner source falls through to the next link.
      class ChainIndex < Bundler::Index
        def search(query)
          name = name_for(query)
          owner = sources.find {|source| !source.search(name).empty? }
          owner ? owner.search(query) : EMPTY_SEARCH
        end

        private

        def name_for(query)
          case query
          when String then query
          when Array then query.first
          else query.name
          end
        end
      end
    end
  end
end
