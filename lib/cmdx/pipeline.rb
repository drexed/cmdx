# frozen_string_literal: true

module CMDx
  # Runs a Workflow's declared task groups. Each group selects a strategy
  # (`:sequential` by default, or `:parallel`). A group failure halts the
  # pipeline by echoing the failed result's signal through `throw!`, which
  # bubbles up through Runtime as the workflow's own failure.
  #
  # Groups may opt into batch semantics with `continue_on_failure: true`,
  # in which case every task in the group runs to completion and all
  # failures are aggregated into the workflow's `errors` (keyed as
  # `"TaskClass.input"` for input/validation errors and `"TaskClass.<status>"`
  # for bare `fail!` reasons) before the pipeline halts on the first
  # failure (declaration order).
  #
  # @see Workflow
  # @see Hooks
  class Pipeline

    # Immutable snapshot {Hooks} pass to each pipeline hook for one dispatch.
    #
    # Symbol methods on the workflow take `(frame)`; blocks and Procs run on
    # the workflow (`self` is the workflow) and receive `(frame)`; `#call`
    # objects receive `(workflow, frame)`.
    #
    # @note Group hooks (`:before_group`, `:after_group`) leave `step_index`,
    #   `step_class`, `step_instance`, and `result` as `nil`. Step hooks
    #   (`:before_step`, `:after_step`) populate those fields; `result` is set
    #   only for `:after_step`. On `:after_group`, `halted` is `true` when any
    #   step in the group produced a `failed?` result (including after
    #   `continue_on_failure: true` aggregation). When a group is skipped via
    #   its `:if`/`:unless`, only `:after_group` runs, with `skipped: true`,
    #   `strategy: nil`, `halted: false`, and no step hooks. Parallel groups
    #   fire step hooks in worker completion order, not declaration order.
    #
    # @see Hooks::EVENTS
    # @see https://drexed.github.io/cmdx/workflows/#pipeline-hooks
    #
    # @attr event [Symbol] hook being fired; one of {Hooks::EVENTS}
    # @attr group_index [Integer] 0-based index in the workflow's declared pipeline
    # @attr group [Workflow::ExecutionGroup] group being run or skipped
    # @attr step_index [Integer, nil] index within the group's `tasks` for step hooks
    # @attr step_class [Class<Task>, nil] declared child class for this step slot
    # @attr step_instance [Task, nil] child instance built before `execute`
    # @attr result [Result, nil] finalized child outcome on `:after_step` only
    # @attr strategy [Symbol, nil] `:sequential` or `:parallel`; `nil` when the group was skipped
    # @attr skipped [Boolean] entire group skipped via group `:if` / `:unless`
    # @attr halted [Boolean] group produced a failure before halt (`:after_group` only)
    Frame = Data.define(:event, :group_index, :group, :step_index, :step_class, :step_instance, :result, :strategy, :skipped, :halted) do
      # @return [Boolean] `true` when `step_index` is `nil` (a group hook frame)
      def group_hook?
        step_index.nil?
      end

      # @return [Boolean] `true` when `step_index` is present (a step hook frame)
      def step_hook?
        !step_index.nil?
      end
    end

    class << self

      # @param workflow [Task] workflow instance whose class includes {Workflow}
      # @return [void]
      def execute(workflow)
        new(workflow).execute
      end

    end

    # @param workflow [Task] workflow instance whose class includes {Workflow}
    def initialize(workflow)
      @workflow = workflow
      @executed = []
    end

    # Iterates every group in the workflow's pipeline, respecting
    # `:if`/`:unless` and the `:strategy` key. Any group that produces a
    # failed result halts execution by throwing through the workflow.
    #
    # On halt, every previously executed task instance whose result is
    # `success?` is sent `#rollback` (when defined) in reverse execution
    # order, providing saga-style compensation. Each compensated result
    # has its `:rolled_back` option flipped to `true`. Skipped tasks are
    # excluded; the failing task itself is rolled back by {Runtime} and
    # is not re-invoked here. Exceptions raised inside a compensator
    # propagate — handling them is the developer's responsibility.
    #
    # @return [void]
    # @raise [ArgumentError] for an unknown strategy
    # @raise [StandardError] anything raised by a task's `#rollback`
    def execute
      @workflow.class.pipeline.each_with_index do |group, group_index|
        unless Util.satisfied?(group.options[:if], group.options[:unless], @workflow)
          run_hooks(:after_group, group_index:, group:, strategy: nil, skipped: true, halted: false)
          next
        end

        strategy = group.options[:strategy] || :sequential
        run_hooks(:before_group, group_index:, group:, strategy:, skipped: false, halted: false)

        halt =
          case strategy
          when :sequential, NilClass
            run_sequential(group, group_index)
          when :parallel
            run_parallel(group, group_index)
          else
            raise ArgumentError, <<~MSG.chomp
              invalid pipeline strategy #{strategy.inspect}; expected one of [:sequential, :parallel].
              See https://drexed.github.io/cmdx/workflows/#group-options
            MSG
          end

        run_hooks(:after_group, group_index:, group:, strategy:, skipped: false, halted: !halt.nil?)

        next unless halt

        rollback_executed!
        @workflow.throw!(halt)
      end
    end

    private

    def run_sequential(group, group_index)
      continue = group.options[:continue_on_failure]
      strategy = group.options[:strategy] || :sequential
      failures = group.tasks.each_with_index.with_object([]) do |(task_class, step_index), bucket|
        instance = task_class.new(@workflow.context)
        run_hooks(:before_step, group_index:, group:, strategy:, step_index:, step_class: task_class, step_instance: instance, skipped: false, halted: false)

        result = instance.execute(strict: false)
        run_hooks(:after_step, group_index:, group:, strategy:, step_index:, step_class: task_class, step_instance: instance, result:, skipped: false, halted: false)

        @executed << [instance, result]
        next unless result.failed?

        bucket << result
        break bucket unless continue
      end

      aggregate(failures, continue:)
    end

    def run_parallel(group, group_index)
      tasks     = group.tasks
      chain     = Chain.current
      size      = group.options[:pool_size] || tasks.size
      continue  = group.options[:continue_on_failure]
      strategy  = :parallel
      entries   = Array.new(tasks.size)
      mutex     = Mutex.new
      seen_fail = false
      cancelled = false

      jobs = tasks.each_with_index.to_a

      # Propagate the workflow's chain into each worker (thread or scheduled fiber)
      # via fiber-local storage; parallel tasks run on a deep_dup'd context.
      on_job = lambda do |(task_class, index)|
        mutex.synchronize { return if cancelled }

        Fiber[Chain::STORAGE_KEY] ||= chain
        ctx_copy = @workflow.context.deep_dup
        instance = task_class.new(ctx_copy)
        run_hooks(:before_step, group_index:, group:, strategy:, step_index: index, step_class: task_class, step_instance: instance, skipped: false, halted: false)

        result = instance.execute(strict: false)
        run_hooks(:after_step, group_index:, group:, strategy:, step_index: index, step_class: task_class, step_instance: instance, result:, skipped: false, halted: false)

        mutex.synchronize do
          entries[index] = [instance, result]

          if result.failed? && !continue && !seen_fail
            seen_fail = true
            cancelled = true
          end
        end
      end

      executor = @workflow.class.executors.resolve(
        group.options[:executor],
        default: @workflow.class.settings.default_executor
      )
      merger = @workflow.class.mergers.resolve(group.options[:merger])

      executor.call(jobs:, concurrency: size, on_job:)

      failures = []
      entries.each do |entry|
        next if entry.nil?

        @executed << entry
        _instance, result = entry

        if result.failed?
          failures << result
        else
          merger.call(@workflow.context, result)
        end
      end

      aggregate(failures, continue:)
    end

    def rollback_executed!
      first_rollback_error = nil

      @executed.reverse_each do |instance, result|
        next unless result.success?
        next unless instance.respond_to?(:rollback)

        old_opts = result.instance_variable_get(:@options)
        new_opts = old_opts.merge(rolled_back: true).freeze
        result.instance_variable_set(:@options, new_opts)

        Telemetry.emit(instance, :task_rolled_back, root: false)

        begin
          instance.rollback
        rescue StandardError => e
          first_rollback_error ||= e
          instance.logger.error do
            "rollback for #{instance.class} (#{instance.tid}) raised: #{Util.to_error_s(e)}"
          end
        end
      end

      raise first_rollback_error if first_rollback_error
    end

    def aggregate(failures, continue:)
      return if failures.empty?
      return failures.first unless continue

      failures.each do |result|
        prefix = result.task.name

        if result.errors.empty?
          message = I18nProxy.tr(result.reason)
          @workflow.errors.add(:"#{prefix}.#{result.status}", message)
        else
          result.errors.each do |key, messages|
            namespaced = :"#{prefix}.#{key}"
            messages.each { |message| @workflow.errors.add(namespaced, message) }
          end
        end
      end

      failures.first
    end

    def run_hooks(event, **kwargs)
      hooks = @workflow.class.hooks
      return unless hooks.key?(event)

      frame = Frame.new(
        event:,
        group_index: kwargs.fetch(:group_index),
        group: kwargs.fetch(:group),
        step_index: kwargs[:step_index],
        step_class: kwargs[:step_class],
        step_instance: kwargs[:step_instance],
        result: kwargs[:result],
        strategy: kwargs[:strategy],
        skipped: kwargs.fetch(:skipped, false),
        halted: kwargs.fetch(:halted, false)
      )

      hooks.process(event, @workflow, frame)
    end

  end
end
