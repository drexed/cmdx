# frozen_string_literal: true

module CMDx
  # Registry of workflow pipeline hooks invoked by {Pipeline} — not task
  # lifecycle {Callbacks}. Hooks run on the **workflow instance** with a
  # {Pipeline::Frame} describing the current group or step.
  #
  # Declare on a workflow class (`before_group`, `after_step`, …), via
  # `register :hook`, or globally on {Configuration#hooks}. Symbol hooks
  # are dispatched with `workflow.send`; blocks and Procs are `instance_exec`'d
  # on the workflow with `(frame)`; other `#call`-ables receive
  # `(workflow, frame)`.
  #
  # Each registration may carry `:if` / `:unless` gates (Symbol, Proc, or
  # any `#call`-able). Gates are evaluated against the workflow with the
  # frame as an extra argument; non-passing gates skip the hook silently.
  #
  # @see Pipeline::Frame
  # @see Workflow
  # @see https://drexed.github.io/cmdx/workflows/#pipeline-hooks
  class Hooks

    # Hook event names {Pipeline} dispatches.
    EVENTS = Set[
      :before_group,
      :after_group,
      :before_step,
      :after_step
    ].freeze

    attr_reader :registry

    def initialize
      @registry = {}
    end

    # @param source [Hooks] registry to duplicate
    # @return [void]
    def initialize_copy(source)
      @registry = source.registry.transform_values(&:dup)
    end

    # Adds a hook for `event`.
    #
    # @param event [Symbol] one of {EVENTS}
    # @param callable [Symbol, #call, nil] method name or callable; pass either this or a block
    # @param block [#call, nil] hook body when `callable` is omitted
    # @param options [Hash{Symbol => Object}]
    # @option options [Symbol, Proc, #call] :if   gate that must evaluate truthy
    # @option options [Symbol, Proc, #call] :unless gate that must evaluate falsy
    # @return [Hooks] self for chaining
    # @raise [ArgumentError] when both `callable` and a block are given, when the
    #   hook type is invalid, or when `event` is unknown
    # @yield the hook body
    def register(event, callable = nil, **options, &block)
      hook = callable || block

      if callable && block
        raise ArgumentError, "hook: provide either a callable or a block, not both"
      elsif !hook.is_a?(Symbol) && !hook.respond_to?(:call)
        raise ArgumentError, <<~MSG.chomp
          hook must be a Symbol or respond to #call (got #{hook.class}).
          See https://drexed.github.io/cmdx/workflows/#pipeline-hooks
        MSG
      elsif !EVENTS.include?(event)
        raise ArgumentError, <<~MSG.chomp
          unknown hook event #{event.inspect}, must be one of #{EVENTS.to_a.inspect}.
          See https://drexed.github.io/cmdx/workflows/#pipeline-hooks
        MSG
      end

      (registry[event] ||= []) << [hook, options.freeze]
      self
    end

    # Drops hooks registered for `event`. With no `callable`, removes every
    # hook for `event`. With a `callable`, removes only entries whose hook
    # matches `callable` by `==`.
    #
    # @param event [Symbol] one of {EVENTS}
    # @param callable [Symbol, #call, nil] optional specific hook to remove
    # @return [Hooks] self for chaining
    # @raise [ArgumentError] when `event` is unknown
    def deregister(event, callable = nil)
      unless EVENTS.include?(event)
        raise ArgumentError, <<~MSG.chomp
          unknown hook event #{event.inspect}, must be one of #{EVENTS.to_a.inspect}.
          See https://drexed.github.io/cmdx/workflows/#pipeline-hooks
        MSG
      end

      if callable.nil?
        registry.delete(event)
      elsif (entries = registry[event])
        entries.reject! { |cb, _opts| cb == callable }
        registry.delete(event) if entries.empty?
      end

      self
    end

    # @param event [Symbol]
    # @return [Boolean] whether a hook is registered under `event`
    def key?(event)
      registry.key?(event)
    end

    # @return [Boolean]
    def empty?
      registry.empty?
    end

    # @return [Integer] number of distinct events with hooks
    def size
      registry.size
    end

    # @return [Integer] total hooks across all events
    def count
      registry.each_value.sum(&:size)
    end

    # Fires each hook registered for `event` against `workflow`. Skips any
    # hook whose `:if`/`:unless` gates fail.
    #
    # @param event [Symbol]
    # @param workflow [Task] workflow instance whose class includes {Workflow}
    # @param frame [Pipeline::Frame] snapshot for this dispatch
    # @return [void]
    def process(event, workflow, frame)
      return if empty?

      entries = registry[event]
      return if entries.nil? || entries.empty?

      entries.each do |callable, options|
        next unless Util.satisfied?(options[:if], options[:unless], workflow, frame)

        invoke(callable, workflow, frame)
      end
    end

    private

    def invoke(callable, workflow, frame)
      case callable
      when Symbol
        workflow.send(callable, frame)
      when Proc
        workflow.instance_exec(frame, &callable)
      else
        return callable.call(workflow, frame) if callable.respond_to?(:call)

        raise ArgumentError, <<~MSG.chomp
          hook must be a Symbol, Proc, or respond to #call (got #{callable.class}).
          See https://drexed.github.io/cmdx/workflows/#pipeline-hooks
        MSG
      end
    end

  end
end
