# frozen_string_literal: true

RSpec.describe CMDx::Hooks do
  subject(:hooks) { described_class.new }

  let(:group) { CMDx::Workflow::ExecutionGroup.new(tasks: [CMDx::Task], options: { strategy: :sequential }) }

  def frame(event, **overrides)
    CMDx::Pipeline::Frame.new(
      event:,
      group_index: 0,
      group:,
      step_index: nil,
      step_class: nil,
      step_instance: nil,
      result: nil,
      strategy: :sequential,
      skipped: false,
      halted: false,
      **overrides
    )
  end

  describe "#register" do
    it "appends to the event registry and returns self" do
      expect(hooks.register(:after_step, :hook)).to be(hooks)
      expect(hooks.registry[:after_step]).to eq([[:hook, {}]])
    end

    it "raises for unknown events" do
      expect { hooks.register(:on_bogus, :hook) }
        .to raise_error(ArgumentError, /unknown hook event :on_bogus/)
    end
  end

  describe "#deregister" do
    it "removes hooks for an event" do
      hooks.register(:before_group, :hook)
      hooks.deregister(:before_group)

      expect(hooks.registry).not_to have_key(:before_group)
    end
  end

  describe "#process" do
    let(:workflow_class) do
      create_workflow_class(name: "HookHost") do
        define_method(:capture) { |f| (context.log ||= []) << f.event }
      end
    end
    let(:workflow) { workflow_class.new }

    it "invokes Symbol hooks on the workflow with the frame" do
      hooks.register(:after_group, :capture)
      hooks.process(:after_group, workflow, frame(:after_group))

      expect(workflow.context[:log]).to eq([:after_group])
    end

    it "instance_exec's Proc hooks with the frame as self block arg" do
      hooks.register(:before_step, proc { |f| (context.log ||= []) << f.step_class })
      hooks.process(
        :before_step,
        workflow,
        frame(:before_step, step_index: 0, step_class: workflow_class)
      )

      expect(workflow.context[:log]).to eq([workflow_class])
    end

    it "skips hooks when :if gate fails" do
      workflow_class.define_method(:ready?) { |_frame = nil| false }
      hooks.register(:after_step, :capture, if: :ready?)
      hooks.process(:after_step, workflow, frame(:after_step))

      expect(workflow.context[:log]).to be_nil
    end

    it "forwards extra args to gated Symbol conditions" do
      workflow_class.define_method(:wants?) { |f| f.event == :after_group }
      hooks.register(:after_group, :capture, if: :wants?)
      hooks.process(:after_group, workflow, frame(:after_group))

      expect(workflow.context[:log]).to eq([:after_group])
    end
  end
end
