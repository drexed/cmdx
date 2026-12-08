# frozen_string_literal: true

RSpec.describe "Workflow pipeline hooks", type: :feature do
  after { CMDx::Chain.clear }

  describe "hook ordering" do
    it "fires group and step hooks in pipeline order" do
      a = create_task_class(name: "StepA") { define_method(:work) { (context.order ||= []) << :a } }
      b = create_task_class(name: "StepB") { define_method(:work) { (context.order ||= []) << :b } }

      workflow = create_workflow_class(name: "OrderedHooks") do
        before_group { (context.log ||= []) << :before_group }
        after_group  { (context.log ||= []) << :after_group }
        before_step  { |f| (context.log ||= []) << [:before_step, f.step_index] }
        after_step   { |f| (context.log ||= []) << [:after_step, f.step_index] }

        task a
        task b
      end

      result = workflow.execute

      expect(result.context[:log]).to eq(
        [
          :before_group,
          [:before_step, 0],
          [:after_step, 0],
          :after_group,
          :before_group,
          [:before_step, 0],
          [:after_step, 0],
          :after_group
        ]
      )
    end
  end

  describe "skipped groups" do
    it "fires after_group with skipped: true and does not run step hooks" do
      task = create_failing_task(name: "Skipped", reason: "nope")
      workflow = create_workflow_class(name: "SkippedGroupHooks") do
        after_group { |f| (context.log ||= []) << [:after_group, f.skipped] }

        tasks task, if: proc { false }
      end

      result = workflow.execute

      expect(result.context[:log]).to eq([[:after_group, true]])
    end
  end

  describe "failure" do
    it "fires after_step and after_group with halted after a failed step" do
      ok = create_task_class(name: "Ok") { define_method(:work) { context.ok = true } }
      bad = create_failing_task(name: "Bad", reason: "boom")

      workflow = create_workflow_class(name: "FailedHooks") do
        after_step  { |f| (context.steps ||= []) << [:after_step, f.result.status] }
        after_group { |f| (context.groups ||= []) << [:after_group, f.halted] }

        task ok
        task bad
      end

      result = workflow.execute

      expect(result).to have_attributes(status: CMDx::Signal::FAILED)
      expect(result.context[:steps]).to eq([[:after_step, CMDx::Signal::SUCCESS], [:after_step, CMDx::Signal::FAILED]])
      expect(result.context[:groups]).to eq([[:after_group, false], [:after_group, true]])
    end
  end

  describe "nested workflow as one step" do
    it "fires step hooks once for the nested workflow class" do
      inner_step = create_task_class(name: "InnerLeaf") { define_method(:work) { context.leaf = true } }
      inner = create_workflow_class(name: "InnerWf") { task inner_step }
      workflow = create_workflow_class(name: "OuterWf") do
        after_step { |f| (context.steps ||= []) << f.step_class.name }

        task inner
      end

      result = workflow.execute

      expect(result.context[:steps].size).to eq(1)
      expect(result.context[:steps].first).to start_with("InnerWf")
    end
  end

  describe "workflow-level gates" do
    it "applies if: on the workflow instead of per-step callbacks" do
      step = create_successful_task(name: "EmitStep")

      workflow = create_workflow_class(name: "GatedHooks") do
        before_execution { context.emit = true }

        after_step :record, if: :emit?
        after_step :skip_record, unless: :emit?

        task step

        define_method(:emit?) { |*_args| context[:emit] }
        define_method(:record) { |f| (context.log ||= []) << [:record, f.step_index] }
        define_method(:skip_record) { |_| context.log = [:should_not_run] }
      end

      result = workflow.execute

      expect(result.context[:log]).to eq([[:record, 0]])
    end
  end
end
