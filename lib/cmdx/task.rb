# frozen_string_literal: true

module CMDx
  # Base class for all units of work. Subclasses override `#work` and
  # declare their contract via `required`, `optional`, `output`, `callbacks`,
  # `retry_on`, `idempotent_by`, `lock_with`, `circuit_breaker`, `rate_limit`,
  # `deprecation`, and `settings`.
  #
  # Invoked via {.execute} (safe) or {.execute!} (strict, raises on failure).
  #
  # Inheritance: every registry accessor (middlewares, callbacks, coercions,
  # validators, executors, mergers, telemetry, inputs, outputs) lazily clones from the
  # superclass's registry (or the global configuration at the top of the
  # hierarchy), so subclasses extend rather than replace.
  #
  # @see Runtime
  # @see Workflow
  class Task

    class << self

      # Declares exceptions to retry on. Builds on the superclass's `Retry`.
      # Passing no exceptions and no options returns the current (possibly
      # inherited) Retry. Pass `false` to disable retries on this class.
      #
      # @param exceptions [Array<Class, false>] exception classes; `false` alone
      #   disables retries on this class
      # @param options [Hash{Symbol => Object}] see {Retry#initialize}
      # @option options [Integer] :limit (see {Retry#initialize})
      # @option options [Float] :delay (see {Retry#initialize})
      # @option options [Float] :max_delay (see {Retry#initialize})
      # @option options [Symbol, Proc, #call] :jitter (see {Retry#initialize})
      # @option options [Symbol, Proc, #call] :if gate `(task, error, attempt)` for retries
      # @option options [Symbol, Proc, #call] :unless gate `(task, error, attempt)` for retries
      # @yield [attempt, delay] optional custom jitter block
      # @return [Retry]
      def retry_on(*exceptions, **options, &)
        @retry_on ||=
          if superclass.respond_to?(:retry_on)
            superclass.retry_on
          else
            Retry.disabled
          end

        @retry_on =
          if exceptions == [false]
            Retry.disabled
          else
            @retry_on.build(exceptions, options, &)
          end
      end

      # Declares a stable idempotency key from context (or a callable). Builds on
      # the superclass's {Idempotency}. Passing no `key` and no options returns the
      # current (possibly inherited) configuration. Pass `false` to disable.
      #
      # @param key [Symbol, String, Proc, #call, false, nil] context key or
      #   resolver; `false` disables idempotency on this class
      # @param options [Hash{Symbol => Object}] see {Idempotency#initialize}
      # @option options [Integer] :ttl (see {Idempotency#initialize})
      # @option options [String] :namespace (see {Idempotency#initialize})
      # @option options [Symbol] :on_duplicate (see {Idempotency#initialize})
      # @option options [Symbol, Proc, #call] :if gate `(task)` for claiming
      # @option options [Symbol, Proc, #call] :unless gate `(task)` for claiming
      # @yieldparam task [Task] optional first argument when the block is
      #   `instance_exec`'d (same as callbacks)
      # @return [Idempotency]
      # @see Idempotency#process
      def idempotent_by(key = nil, **options, &block)
        @idempotent_by ||=
          if superclass.respond_to?(:idempotent_by)
            superclass.idempotent_by
          else
            Idempotency.disabled
          end

        @idempotent_by =
          if key == false
            Idempotency.disabled
          else
            @idempotent_by.build(key || block, options)
          end
      end

      # Declares a distributed lock from context (or a callable). Builds on the
      # superclass's {Lock}. Passing no `key` and no options returns the current
      # (possibly inherited) configuration. Pass `false` to disable.
      #
      # @param key [Symbol, String, Proc, #call, false, nil] context key or
      #   resolver; `false` disables locking on this class
      # @param options [Hash{Symbol => Object}] see {Lock#initialize}
      # @option options [Integer] :ttl (see {Lock#initialize})
      # @option options [String] :namespace (see {Lock#initialize})
      # @option options [Numeric, false, nil] :wait (see {Lock#initialize})
      # @option options [Symbol] :on_busy (see {Lock#initialize})
      # @option options [Symbol, Proc, #call] :if gate `(task)` for acquiring
      # @option options [Symbol, Proc, #call] :unless gate `(task)` for acquiring
      # @yieldparam task [Task] optional first argument when the block is
      #   `instance_exec`'d (same as callbacks)
      # @return [Lock]
      # @see Lock#process
      def lock_with(key = nil, **options, &block)
        @lock_with ||=
          if superclass.respond_to?(:lock_with)
            superclass.lock_with
          else
            Lock.disabled
          end

        @lock_with =
          if key == false
            Lock.disabled
          else
            @lock_with.build(key || block, options)
          end
      end

      # Declares a shared circuit breaker for the task. Builds on the
      # superclass's {CircuitBreaker}. Passing no `key` and no options returns the
      # current (possibly inherited) configuration. Pass `false` to disable.
      #
      # @param key [Symbol, String, Proc, #call, false, nil] `:class` scopes one
      #   breaker per task class; other forms resolve a store segment like
      #   {Idempotency}; `false` disables the breaker on this class
      # @param options [Hash{Symbol => Object}] see {CircuitBreaker#initialize}
      # @option options [Integer] :threshold (see {CircuitBreaker#initialize})
      # @option options [Integer] :cool_off (see {CircuitBreaker#initialize})
      # @option options [Integer] :window (see {CircuitBreaker#initialize})
      # @option options [String] :namespace (see {CircuitBreaker#initialize})
      # @option options [Symbol] :on_open (see {CircuitBreaker#initialize})
      # @option options [Array<Class>] :on (see {CircuitBreaker#initialize})
      # @option options [Symbol, Proc, #call] :if gate `(task)` before checking
      # @option options [Symbol, Proc, #call] :unless gate `(task)` before checking
      # @yieldparam task [Task] optional first argument when the block is
      #   `instance_exec`'d (same as callbacks)
      # @return [CircuitBreaker]
      # @see CircuitBreaker#process
      def circuit_breaker(key = nil, **options, &block)
        @circuit_breaker ||=
          if superclass.respond_to?(:circuit_breaker)
            superclass.circuit_breaker
          else
            CircuitBreaker.disabled
          end

        @circuit_breaker =
          if key == false
            CircuitBreaker.disabled
          else
            @circuit_breaker.build(key || block, options)
          end
      end

      # Declares a shared rate limit for the task. Builds on the superclass's
      # {RateLimit}. Passing no `key` and no options returns the current
      # (possibly inherited) configuration. Pass `false` to disable.
      #
      # @param key [Symbol, String, Proc, #call, false, nil] `:class` scopes one
      #   limit per task class; other forms resolve a store segment like
      #   {Idempotency}; `false` disables rate limiting on this class
      # @param options [Hash{Symbol => Object}] see {RateLimit#initialize}
      # @option options [Integer] :max (see {RateLimit#initialize})
      # @option options [Integer] :per (see {RateLimit#initialize})
      # @option options [Symbol, #call] :limiter (see {RateLimit#initialize})
      # @option options [Numeric] :cost (see {RateLimit#initialize})
      # @option options [String] :namespace (see {RateLimit#initialize})
      # @option options [Symbol] :on_limit (see {RateLimit#initialize})
      # @option options [Symbol, Proc, #call] :if gate `(task)` before checking
      # @option options [Symbol, Proc, #call] :unless gate `(task)` before checking
      # @yieldparam task [Task] optional first argument when the block is
      #   `instance_exec`'d (same as callbacks)
      # @return [RateLimit]
      # @see RateLimit#process
      # @see StoreKey.task_key
      def rate_limit(key = nil, **options, &block)
        @rate_limit ||=
          if superclass.respond_to?(:rate_limit)
            superclass.rate_limit
          else
            RateLimit.disabled
          end

        @rate_limit =
          if key == false
            RateLimit.disabled
          else
            @rate_limit.build(key || block, options)
          end
      end

      # Reads or extends this class's {Settings}. Inherits from the superclass.
      #
      # @param options [Hash{Symbol => Object}] merged onto the current settings
      # @option options [Logger] :logger (see {Settings#initialize})
      # @option options [#call] :log_formatter (see {Settings#initialize})
      # @option options [Integer] :log_level (see {Settings#initialize})
      # @option options [#call] :backtrace_cleaner (see {Settings#initialize})
      # @option options [Array<Symbol>] :log_exclusions (see {Settings#initialize})
      # @option options [Array<Symbol, String>] :tags (see {Settings#initialize})
      # @option options [Boolean] :strict_context (see {Settings#initialize})
      # @option options [#call] :correlation_id callable returning a String id
      #   resolved once by {Runtime} when the root chain is acquired; surfaces
      #   as `result.xid` (see {Settings#correlation_id})
      # @option options [Symbol, nil] :default_executor (see {Settings#default_executor})
      # @return [Settings]
      def settings(options = EMPTY_HASH)
        @settings ||=
          if superclass.respond_to?(:settings)
            superclass.settings.build(options)
          else
            Settings.new(options)
          end

        return @settings if options.empty?

        @settings = @settings.build(options)
      end

      # @return [Middlewares] cloned from superclass/configuration on first call
      def middlewares
        @middlewares ||=
          if superclass.respond_to?(:middlewares)
            superclass.middlewares.dup
          else
            CMDx.configuration.middlewares.dup
          end
      end

      # @return [Callbacks] cloned from superclass/configuration on first call
      def callbacks
        @callbacks ||=
          if superclass.respond_to?(:callbacks)
            superclass.callbacks.dup
          else
            CMDx.configuration.callbacks.dup
          end
      end

      # Workflow pipeline {Hooks} registry — cloned from superclass or
      # {Configuration#hooks} on first call. Only workflows include meaningful
      # entries; {Pipeline} dispatches hooks with a {Pipeline::Frame}.
      #
      # @return [Hooks]
      def hooks
        @hooks ||=
          if superclass.respond_to?(:hooks)
            superclass.hooks.dup
          else
            CMDx.configuration.hooks.dup
          end
      end

      Callbacks::EVENTS.each do |event|
        define_method(event) do |callable = nil, **options, &block|
          register(:callback, event, callable, **options, &block)
        end
      end

      # @return [Telemetry] cloned from superclass/configuration on first call
      def telemetry
        @telemetry ||=
          if superclass.respond_to?(:telemetry)
            superclass.telemetry.dup
          else
            CMDx.configuration.telemetry.dup
          end
      end

      # @return [Coercions] cloned from superclass/configuration on first call
      def coercions
        @coercions ||=
          if superclass.respond_to?(:coercions)
            superclass.coercions.dup
          else
            CMDx.configuration.coercions.dup
          end
      end

      # @return [Validators] cloned from superclass/configuration on first call
      def validators
        @validators ||=
          if superclass.respond_to?(:validators)
            superclass.validators.dup
          else
            CMDx.configuration.validators.dup
          end
      end

      # @return [Executors] cloned from superclass/configuration on first call
      def executors
        @executors ||=
          if superclass.respond_to?(:executors)
            superclass.executors.dup
          else
            CMDx.configuration.executors.dup
          end
      end

      # @return [Mergers] cloned from superclass/configuration on first call
      def mergers
        @mergers ||=
          if superclass.respond_to?(:mergers)
            superclass.mergers.dup
          else
            CMDx.configuration.mergers.dup
          end
      end

      # @return [Retriers] cloned from superclass/configuration on first call
      def retriers
        @retriers ||=
          if superclass.respond_to?(:retriers)
            superclass.retriers.dup
          else
            CMDx.configuration.retriers.dup
          end
      end

      # @return [Limiters] cloned from superclass/configuration on first call
      def limiters
        @limiters ||=
          if superclass.respond_to?(:limiters)
            superclass.limiters.dup
          else
            CMDx.configuration.limiters.dup
          end
      end

      # @return [Deprecators] cloned from superclass/configuration on first call
      def deprecators
        @deprecators ||=
          if superclass.respond_to?(:deprecators)
            superclass.deprecators.dup
          else
            CMDx.configuration.deprecators.dup
          end
      end

      # Dispatches to the appropriate registry's `register` method.
      #
      # @param type [:middleware, :callback, :hook, :coercion, :validator, :executor, :merger, :retrier, :limiter, :deprecator, :input, :output]
      # @return [Object] the registry's self
      # @raise [ArgumentError] when `type` is unknown
      def register(type, ...)
        case type
        when :middleware
          middlewares.register(...)
        when :callback
          callbacks.register(...)
        when :hook
          hooks.register(...)
        when :coercion
          coercions.register(...)
        when :validator
          validators.register(...)
        when :executor
          executors.register(...)
        when :merger
          mergers.register(...)
        when :retrier
          retriers.register(...)
        when :limiter
          limiters.register(...)
        when :deprecator
          deprecators.register(...)
        when :input
          inputs.register(self, ...)
        when :output
          outputs.register(...)
        else
          raise ArgumentError, <<~MSG.chomp
            unknown registry type #{type.inspect};
            expected one of [:middleware, :callback, :hook, :coercion, :validator, :executor, :merger, :retrier, :limiter, :deprecator, :input, :output].
            See https://drexed.github.io/cmdx/configuration/#registrations-register-deregister
          MSG
        end
      end

      # Dispatches to the appropriate registry's `deregister` method.
      #
      # @param type [:middleware, :callback, :hook, :coercion, :validator, :executor, :merger, :retrier, :limiter, :deprecator, :input, :output]
      # @return [Object] the registry's self
      # @raise [ArgumentError] when `type` is unknown
      def deregister(type, ...)
        case type
        when :middleware
          middlewares.deregister(...)
        when :callback
          callbacks.deregister(...)
        when :hook
          hooks.deregister(...)
        when :coercion
          coercions.deregister(...)
        when :validator
          validators.deregister(...)
        when :executor
          executors.deregister(...)
        when :merger
          mergers.deregister(...)
        when :retrier
          retriers.deregister(...)
        when :limiter
          limiters.deregister(...)
        when :deprecator
          deprecators.deregister(...)
        when :input
          inputs.deregister(self, ...)
        when :output
          outputs.deregister(...)
        else
          raise ArgumentError, <<~MSG.chomp
            unknown registry type #{type.inspect};
            expected one of [:middleware, :callback, :hook, :coercion, :validator, :executor, :merger, :retrier, :limiter, :deprecator, :input, :output].
            See https://drexed.github.io/cmdx/configuration/#registrations-register-deregister
          MSG
        end
      end

      # Reads, sets, or inherits the task class's {Deprecation}. With a
      # `value` or block, replaces any current deprecation. Otherwise returns
      # the locally defined one, or the superclass's.
      #
      # @param value [:log, :warn, :error, Symbol, Proc, #call, nil]
      # @param block [#call, nil] optional block used as the deprecation callable
      # @param options [Hash{Symbol => Object}] `:if`/`:unless` conditions (see {Deprecation#initialize})
      # @option options [Symbol, Proc, #call] :if (see {Deprecation#initialize})
      # @option options [Symbol, Proc, #call] :unless (see {Deprecation#initialize})
      # @return [Deprecation, nil]
      # @yield optional block used as the deprecation callable
      def deprecation(value = nil, **options, &block)
        if value || block
          @deprecation = Deprecation.new(value || block, options)
        elsif defined?(@deprecation)
          @deprecation
        elsif superclass.respond_to?(:deprecation)
          superclass.deprecation
        end
      end

      # Reads, or declares more, inputs. With no names, returns the registry;
      # with names, registers them and defines accessors.
      #
      # @param names [Array<Symbol>]
      # @param options [Hash{Symbol => Object}] see {Input#initialize}
      # @option options [String] :description (also accepts `:desc`)
      # @option options [Symbol] :as overrides the accessor name
      # @option options [Boolean, String] :prefix prefix for the accessor name
      # @option options [Boolean, String] :suffix suffix for the accessor name
      # @option options [Symbol, Proc, #call] :source (`:context`) where to fetch from
      # @option options [Object, Symbol, Proc, #call] :default
      # @option options [Symbol, Proc, #call] :transform mutator applied after coercion
      # @option options [Symbol, Proc, #call] :if
      # @option options [Symbol, Proc, #call] :unless
      # @option options [Boolean] :required
      # @option options [Boolean] :allow_nil (see {Input#allow_nil})
      # @option options [Object] :coerce (see {Coercions#extract})
      # @option options [Object] :validate (see {Validators#extract})
      # @yield nested-input DSL block (see {Inputs::ChildBuilder})
      # @return [Inputs]
      def inputs(*names, **options, &)
        @inputs ||=
          if superclass.respond_to?(:inputs)
            superclass.inputs.dup
          else
            Inputs.new
          end

        return @inputs if names.empty?

        @inputs.register(self, *names, **options, &)
      end
      alias input inputs

      # Declares optional inputs (shorthand for `inputs ..., required: false`).
      # An explicit `required:` in `options` is ignored — use {.inputs} when
      # you need to set the flag dynamically.
      #
      # @param names [Array<Symbol>]
      # @param options [Hash{Symbol => Object}] see {Input#initialize}
      # @option options [String] :description (also accepts `:desc`)
      # @option options [Symbol] :as overrides the accessor name
      # @option options [Boolean, String] :prefix prefix for the accessor name
      # @option options [Boolean, String] :suffix suffix for the accessor name
      # @option options [Symbol, Proc, #call] :source (`:context`) where to fetch from
      # @option options [Object, Symbol, Proc, #call] :default
      # @option options [Symbol, Proc, #call] :transform mutator applied after coercion
      # @option options [Symbol, Proc, #call] :if
      # @option options [Symbol, Proc, #call] :unless
      # @option options [Boolean] :allow_nil (see {Input#allow_nil})
      # @option options [Object] :coerce (see {Coercions#extract})
      # @option options [Object] :validate (see {Validators#extract})
      # @yield nested-input DSL block (see {Inputs::ChildBuilder})
      def optional(*names, **options, &)
        register(:input, *names, **options, required: false, &)
      end

      # Declares required inputs (shorthand for `inputs ..., required: true`).
      # An explicit `required:` in `options` is ignored — use {.inputs} when
      # you need to set the flag dynamically.
      #
      # @param names [Array<Symbol>]
      # @param options [Hash{Symbol => Object}] see {Input#initialize}
      # @option options [String] :description (also accepts `:desc`)
      # @option options [Symbol] :as overrides the accessor name
      # @option options [Boolean, String] :prefix prefix for the accessor name
      # @option options [Boolean, String] :suffix suffix for the accessor name
      # @option options [Symbol, Proc, #call] :source (`:context`) where to fetch from
      # @option options [Object, Symbol, Proc, #call] :default
      # @option options [Symbol, Proc, #call] :transform mutator applied after coercion
      # @option options [Symbol, Proc, #call] :if
      # @option options [Symbol, Proc, #call] :unless
      # @option options [Boolean] :allow_nil (see {Input#allow_nil})
      # @option options [Object] :coerce (see {Coercions#extract})
      # @option options [Object] :validate (see {Validators#extract})
      # @yield nested-input DSL block (see {Inputs::ChildBuilder})
      def required(*names, **options, &)
        register(:input, *names, **options, required: true, &)
      end

      # @return [Hash{Symbol => Hash}] serialized input definitions
      def inputs_schema
        inputs.registry.transform_values(&:to_h)
      end

      # Reads, or declares more, outputs. With no keys, returns the registry.
      #
      # @param keys [Array<Symbol>]
      # @param options [Hash{Symbol => Object}] see {Output#initialize}
      # @option options [String] :description (also accepts `:desc`)
      # @option options [Symbol, Proc, #call] :if
      # @option options [Symbol, Proc, #call] :unless
      # @option options [Object, Symbol, Proc, #call] :default
      # @return [Outputs]
      def outputs(*keys, **options)
        @outputs ||=
          if superclass.respond_to?(:outputs)
            superclass.outputs.dup
          else
            Outputs.new
          end

        return @outputs if keys.empty?

        @outputs.register(*keys, **options)
      end
      alias output outputs

      # @return [Hash{Symbol => Hash}] serialized output definitions
      def outputs_schema
        outputs.registry.transform_values(&:to_h)
      end

      # @return [String] `"Workflow"` when the class includes {Workflow}, else `"Task"`
      def type
        @type ||= include?(Workflow) ? "Workflow" : "Task"
      end

      # Executes the task. Never raises on failure; inspect the returned
      # {Result} instead.
      #
      # @param context [Hash, Context, #context, #to_h]
      # @yieldparam result [Result]
      # @return [Result, Object] the yielded block's value when a block is given
      def execute(context = EMPTY_HASH, &)
        new(context).execute(strict: false, &)
      end
      alias call execute

      # Strict execution. Raises {Fault} (or the underlying exception) on
      # failure; otherwise identical to {.execute}.
      #
      # @param context [Hash, Context, #context, #to_h]
      # @yieldparam result [Result]
      # @return [Result, Object]
      # @raise [Fault, StandardError] on task failure
      def execute!(context = EMPTY_HASH, &)
        new(context).execute(strict: true, &)
      end
      alias call! execute!

      private

      def define_input_reader(input)
        accessor = input.accessor_name

        if method_defined?(accessor) || private_method_defined?(accessor)
          raise DefinitionError, <<~MSG.chomp
            Cannot define input #{accessor.inspect}: ##{accessor} is already defined on #{self}.

            Typical cause #1: there's a method or private method with the same name as the input.

            Typical cause #2: two sibling `inputs` groups declare the same nested name
            (for example `inputs :a, :b do ... required :x ... end`, which defines `:x` twice).

            Fix: rename with `:as`, `:prefix`, or `:suffix`, or give each parent its own
            `inputs ... do ... end` block so nested accessors do not collide.

            https://drexed.github.io/cmdx/inputs/definitions
          MSG
        end

        define_method(accessor) { instance_variable_get(input.ivar_name) }
        input.children.each { |child| define_input_reader(child) }
      end

      def undefine_input_reader(input)
        accessor = input.accessor_name
        undef_method(accessor) if method_defined?(accessor)
        input.children.each { |child| undefine_input_reader(child) }
      end

    end

    attr_reader :tid, :context, :errors, :metadata
    alias ctx context

    # @param context [Hash, Context, #context, #to_h]
    # @note The built {Context} inherits `strict` mode from
    #   {Settings#strict_context} (falling back to
    #   {Configuration#strict_context}), so dynamic reads for unknown keys
    #   raise `NoMethodError` instead of returning `nil`.
    def initialize(context = EMPTY_HASH)
      @metadata = {}
      @tid      = SecureRandom.uuid_v7
      @errors   = Errors.new
      @context  = Context.build(context).tap do |c|
        c.strict = self.class.settings.strict_context
      end
    end

    # Executes this task instance through {Runtime}.
    #
    # @param strict [Boolean] when `true`, re-raises {Fault}/exceptions on failure;
    #   when `false`, swallows them and returns the {Result}
    # @yieldparam result [Result]
    # @return [Result, Object] the yielded block's value when a block is given,
    #   otherwise the {Result}
    # @raise [Fault, StandardError] only when `strict: true` and the task fails
    def execute(strict: false)
      result = Runtime.execute(self, strict:)
      block_given? ? yield(result) : result
    end
    alias call execute

    # @return [Logger] a logger tailored to this task's settings
    def logger
      @logger ||= LoggerProxy.logger(self)
    end

    # The task's core logic. Subclasses must override.
    #
    # @abstract
    # @return [void]
    # @raise [ImplementationError] when the subclass doesn't override
    def work
      raise ImplementationError, <<~MSG.chomp
        #{self.class} must implement #work.
        See https://drexed.github.io/cmdx/basics/setup/#structure
      MSG
    end

    # Halts `#work` early with a successful outcome. Any `sigdata` is merged
    # onto {#metadata} before the signal is thrown.
    #
    # @param reason [String, nil] human-readable explanation surfaced on the {Result}
    # @param sigdata [Hash{Symbol => Object}] extra metadata merged into {#metadata}
    # @return [void] never returns; throws {Signal::TAG}
    # @raise [FrozenTaskError] when the task has already been executed
    def success!(reason = nil, **sigdata)
      if frozen?
        raise FrozenTaskError, <<~MSG.chomp
          cannot call :success! on #{self.class}; the task has already been executed and frozen.
          See https://drexed.github.io/cmdx/outcomes/result/#lifecycle-predicates
        MSG
      end

      metadata.merge!(sigdata) unless sigdata.empty?
      throw(Signal::TAG, Signal.success(reason, metadata:))
    end

    # Halts `#work` and marks the {Result} as `skipped`. Any `sigdata` is merged
    # onto {#metadata} before the signal is thrown.
    #
    # @param reason [String, nil] human-readable explanation surfaced on the {Result}
    # @param sigdata [Hash{Symbol => Object}] extra metadata merged into {#metadata}
    # @return [void] never returns; throws {Signal::TAG}
    # @raise [FrozenTaskError] when the task has already been executed
    def skip!(reason = nil, **sigdata)
      if frozen?
        raise FrozenTaskError, <<~MSG.chomp
          cannot call :skip! on #{self.class}; the task has already been executed and frozen.
          See https://drexed.github.io/cmdx/outcomes/result/#lifecycle-predicates
        MSG
      end

      metadata.merge!(sigdata) unless sigdata.empty?
      throw(Signal::TAG, Signal.skipped(reason, metadata:))
    end

    # Halts `#work` and marks the {Result} as `failed`. Captures the current
    # caller frames for the {Fault} backtrace and merges any `sigdata` onto
    # {#metadata} before the signal is thrown.
    #
    # @param reason [String, nil] human-readable explanation surfaced on the {Result}/{Fault}
    # @param sigdata [Hash{Symbol => Object}] extra metadata merged into {#metadata}
    # @return [void] never returns; throws {Signal::TAG}
    # @raise [FrozenTaskError] when the task has already been executed
    def fail!(reason = nil, **sigdata)
      if frozen?
        raise FrozenTaskError, <<~MSG.chomp
          cannot call :fail! on #{self.class}; the task has already been executed and frozen.
          See https://drexed.github.io/cmdx/outcomes/result/#lifecycle-predicates
        MSG
      end

      metadata.merge!(sigdata) unless sigdata.empty?
      throw(Signal::TAG, Signal.failed(reason, metadata:, backtrace: caller_locations(1)))
    end

    # Echoes another {Result} or {Signal}'s failure outcome from this task. A
    # no-op when `other` is not failed, letting callers conditionally bubble up
    # nested failures without branching. Captures caller frames for the {Fault}
    # backtrace and merges any `sigdata` onto {#metadata} before the signal is
    # thrown.
    #
    # @param other [Result, Signal] upstream outcome to mirror
    # @param sigdata [Hash{Symbol => Object}] extra metadata merged into {#metadata}
    # @return [void, nil] returns `nil` when `other` is not failed; otherwise throws {Signal::TAG}
    # @raise [FrozenTaskError] when the task has already been executed
    def throw!(other, **sigdata)
      if frozen?
        raise FrozenTaskError, <<~MSG.chomp
          cannot call :throw! on #{self.class}; the task has already been executed and frozen.
          See https://drexed.github.io/cmdx/outcomes/result/#lifecycle-predicates
        MSG
      end

      return unless other.failed?

      metadata.merge!(sigdata) unless sigdata.empty?
      throw(Signal::TAG, Signal.echoed(other, metadata:, backtrace: caller_locations(1)))
    end

  end
end
