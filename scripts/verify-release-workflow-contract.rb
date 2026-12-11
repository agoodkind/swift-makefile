#!/usr/bin/env ruby
# frozen_string_literal: true

# Verifies the structural contract for the reusable Swift release workflow,
# its repository caller workflow, and swift-release.mk.
#
# Purpose:
#   Checks inputs, outputs, secrets, concurrency settings, job gates, step
#   ordering, checksum refresh and verification steps, and local metadata
#   execution without network access.
#
# Callers:
#   Tests/SwiftMkCoreTests/ReleaseWorkflowContractTests.swift
#   Manual CLI invocation during release workflow edits.
#
# Inputs:
#   ARGV[0]  Path to the reusable workflow file to verify
#            (for example, .github/workflows/_release.yml).
#            The script derives the repository root three directories above
#            this path to load .github/workflows/release.yml,
#            swift-release.mk, and bootstrap.mk.
#
# Exit codes:
#   0  All workflow, caller, makefile, and local metadata checks passed.
#   1  The workflow path argument was omitted, a required file failed to load,
#      or a contract assertion failed.

require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

module ReleaseWorkflowContract
  CHECKOUT_ACTION = "actions/checkout@v7"
  UPLOAD_ARTIFACT_ACTION = "actions/upload-artifact@v7"
  DOWNLOAD_ARTIFACT_ACTION = "actions/download-artifact@v8"
  SETUP_NODE_ACTION = "actions/setup-node@v7"

  ENGINE_CHECKOUT_STEP_NAME = "Check out the swift-makefile engine"
  ENGINE_PATH = ".swift-makefile"
  CHECKSUM_SCRIPT = ".swift-makefile/scripts/release-checksums.sh"
  RESOLVE_SOURCE_COMMAND = "bash .swift-makefile/.github/actions/resolve-release-source/resolve.sh"

  STAPLED_ARTIFACT_NAME = "release-dist-stapled-${{ needs.meta.outputs.tag }}"
  SOURCE_ENABLED_EXPRESSION = "${{ needs.source.outputs.enabled == 'true' }}"
  SOURCE_SHA_EXPRESSION = "${{ needs.meta.outputs.source_sha }}"
  RELEASE_TAG_EXPRESSION = "${{ needs.meta.outputs.release_tag }}"
  RELEASE_TRACK_EXPRESSION = "${{ needs.meta.outputs.release_track }}"
  CALLER_RELEASE_TRACK_EXPRESSION =
    "${{ github.event_name == 'pull_request' && 'prerelease' " \
    "|| github.event_name == 'workflow_dispatch' && inputs.release-track || '' }}"

  EXPECTED_WORKFLOW_OUTPUTS = %w[
    artifact-version
    build-version
    marketing-version
    release-tag
    release-track
    source-sha
  ].freeze

  OPTIONAL_CONTRACT_INPUTS = {
    "release-track" => { default: "", label: "legacy release track" },
    "release-on-merge" => { default: "manual", label: "release on merge" },
    "allow-source-sha" => { default: false, label: "legacy source SHA acknowledgement" }
  }.freeze

  DEFAULT_CONTRACT_INPUTS = {
    "pool-queue-timeout-seconds" => { default: 180, label: "pool queue timeout default" },
    "post-publish-command" => { default: "", label: "post-publish-command default" },
    "post-publish-working-directory" => { default: "", label: "post-publish-working-directory default" },
    "post-publish-node-version" => { default: "", label: "post-publish-node-version default" },
    "post-publish-timeout-minutes" => { default: 45, label: "post-publish-timeout-minutes default" }
  }.freeze

  POST_PUBLISH_SECRETS = (1..4).map { |index| "POST_PUBLISH_SECRET_#{index}" }.freeze

  EXPECTED_DISPATCH_INPUTS = %w[
    allow-source-sha
    candidate-asset-pattern
    candidate-tag
    release-track
    source-sha
  ].freeze

  RELEASE_MAKEFILE_MARKERS = {
    'prerelease_arg="--prerelease"' => "pre-release publishing flag is missing",
    'if [ -n "$${RELEASE_TRACK:-}" ]' => "legacy release publishing is missing",
    "RELEASE_SOURCE_SHA:-$${GITHUB_SHA" => "publish source SHA is missing"
  }.freeze

  NETWORK_STUB_SCRIPT = <<~'SCRIPT'
    #!/usr/bin/env bash
    set -euo pipefail

    printf '%s\n' "$0" >> "${NETWORK_LOG}"
    exit 127
  SCRIPT

  SWIFT_MK_STUB_SCRIPT = <<~'SCRIPT'
    #!/usr/bin/env bash
    set -euo pipefail

    if [[ "${1:-}" != "version-meta" ]]; then
      printf 'unexpected swift-mk command: %s\n' "$*" >&2
      exit 2
    fi

    printf 'release_tag=test-prerelease\n'
    printf 'release_track=prerelease\n'
    printf 'artifact_version=test-prerelease\n'
    printf 'build_version=123\n'
    printf 'marketing_version=1.2.3\n'
  SCRIPT

  class Verifier
    def self.run(argv)
      workflow_path = argv[0]
      usage = "usage: verify-release-workflow-contract.rb <workflow-path>"
      abort "release workflow contract: #{usage}" if workflow_path.nil?
      abort "release workflow contract: #{usage}" if workflow_path.empty?

      new(workflow_path).verify
    end

    def initialize(workflow_path)
      @workflow_source = File.read(workflow_path)
      @workflow = YAML.load_file(workflow_path)
      @repository_root = derive_repository_root(workflow_path)
      @triggers = triggers_for(@workflow)
      @workflow_inputs = @triggers.dig("workflow_call", "inputs")
      require_present(@workflow_inputs, "workflow_call inputs are missing")
    end

    def verify
      verify_workflow_interface
      verify_source_job
      verify_runner_planning_jobs
      verify_meta_job
      verify_build_job
      verify_publish_job
      verify_post_publish_job
      verify_caller_workflow
      verify_release_makefile
    end

    private

    def derive_repository_root(workflow_path)
      workflows_dir = File.dirname(workflow_path)
      github_dir = File.dirname(workflows_dir)
      File.expand_path(File.dirname(github_dir))
    end

    def fail_contract(message)
      abort "release workflow contract: #{message}"
    end

    def require_value(actual, expected, label)
      return if actual == expected

      fail_contract("#{label} was #{actual.inspect}, expected #{expected.inspect}")
    end

    def require_present(value, message)
      return unless value.nil?

      fail_contract(message)
    end

    def require_includes(text, expected, message)
      return if text.include?(expected)

      fail_contract(message)
    end

    def require_absent(text, forbidden, message)
      return unless text.include?(forbidden)

      fail_contract(message)
    end

    def require_order(earlier_index, later_index, message)
      return if earlier_index < later_index

      fail_contract(message)
    end

    def triggers_for(document)
      triggers = document["on"]
      return triggers unless triggers.nil?

      document.fetch(true)
    end

    def require_job(document, job_name)
      job = document.dig("jobs", job_name)
      require_present(job, "job #{job_name.inspect} is missing")
      job
    end

    def find_step_by_name(steps, name)
      steps.find { |step| step["name"] == name }
    end

    def require_step_by_name(steps, name, label)
      step = find_step_by_name(steps, name)
      require_present(step, "#{label} step #{name.inspect} is missing")
      step
    end

    def require_step_index(steps, name, label)
      index = steps.index { |step| step["name"] == name }
      require_present(index, "#{label} step #{name.inspect} is missing")
      index
    end

    def require_step_by_action(steps, action, label)
      step = steps.find { |candidate| candidate["uses"] == action }
      require_present(step, "#{label} action #{action.inspect} is missing")
      step
    end

    def matches_artifact_step?(step, action, artifact_name)
      return false unless step["uses"] == action
      return false unless step.dig("with", "name") == artifact_name

      true
    end

    def require_artifact_step_index(steps, action, artifact_name, message)
      index = steps.index { |step| matches_artifact_step?(step, action, artifact_name) }
      require_present(index, message)
      index
    end

    def require_source_checkout(steps, label)
      checkout = require_step_by_action(steps, CHECKOUT_ACTION, "#{label} source checkout")
      require_value(checkout.dig("with", "ref"), SOURCE_SHA_EXPRESSION, "#{label} source checkout")
      steps.index(checkout)
    end

    def require_engine_checkout_step(checkout, label)
      require_present(checkout, "#{label} engine checkout is missing")
      require_value(checkout.fetch("uses"), CHECKOUT_ACTION, "#{label} engine checkout action")
      require_value(checkout.dig("with", "repository"), "${{ job.workflow_repository }}", "#{label} engine repository")
      require_value(checkout.dig("with", "ref"), "${{ job.workflow_sha }}", "#{label} engine revision")
      require_value(checkout.dig("with", "path"), ENGINE_PATH, "#{label} engine path")
    end

    def require_named_engine_checkout(steps, label)
      index = steps.index { |step| step["name"] == ENGINE_CHECKOUT_STEP_NAME }
      require_present(index, "#{label} engine checkout is missing")
      require_engine_checkout_step(steps.fetch(index), label)
      index
    end

    def require_checksum_step(steps, step_name:, mode:, label:)
      index = require_step_index(steps, step_name, label)
      step = steps.fetch(index)
      expected_command = "bash #{CHECKSUM_SCRIPT} #{mode} \"${DIST_DIR}\""

      require_value(step["if"], nil, "#{label} gate")
      require_value(step.fetch("run"), expected_command, "#{label} command")
      require_value(step.dig("env", "DIST_DIR"), "${{ inputs.dist-dir }}", "#{label} dist folder")
      index
    end

    def write_executable(path, contents)
      File.write(path, contents)
      File.chmod(0o755, path)
    end

    def verify_workflow_interface
      outputs = @triggers.dig("workflow_call", "outputs")
      require_present(outputs, "reusable workflow outputs are missing")
      require_value(outputs.keys.sort, EXPECTED_WORKFLOW_OUTPUTS, "reusable workflow outputs")

      OPTIONAL_CONTRACT_INPUTS.each do |name, spec|
        input = @workflow_inputs.fetch(name)
        require_value(input["default"], spec.fetch(:default), "#{spec.fetch(:label)} default")
        require_value(input["required"], nil, "#{spec.fetch(:label)} requirement")
      end

      DEFAULT_CONTRACT_INPUTS.each do |name, spec|
        require_value(@workflow_inputs.dig(name, "default"), spec.fetch(:default), spec.fetch(:label))
      end

      secrets = @triggers.dig("workflow_call", "secrets")
      require_present(secrets, "workflow_call secrets are missing")
      POST_PUBLISH_SECRETS.each do |name|
        require_value(secrets.dig(name, "required"), false, "#{name} requirement")
      end

      require_value(@workflow.dig("concurrency", "group"), "release-${{ github.repository }}", "concurrency group")
      require_value(@workflow.dig("concurrency", "cancel-in-progress"), false, "concurrency cancellation")
      require_absent(@workflow_source, "replace(", "unsupported expression replace is present")
    end

    def verify_source_job
      source_job = require_job(@workflow, "source")
      source_steps = source_job.fetch("steps")

      require_value(source_job.dig("outputs", "enabled"), "${{ steps.resolve.outputs.enabled }}", "source enabled output")
      require_value(
        source_job.dig("outputs", "release_track"),
        "${{ steps.resolve.outputs.release_track }}",
        "source release track output"
      )

      source_checkout = require_step_by_action(source_steps, CHECKOUT_ACTION, "source resolver")
      require_engine_checkout_step(source_checkout, "source resolver")

      source_step = require_step_by_name(source_steps, "Resolve source", "source")
      require_value(source_step.fetch("run"), RESOLVE_SOURCE_COMMAND, "source resolver")
      require_value(source_step.dig("env", "RELEASE_ON_MERGE"), "${{ inputs.release-on-merge }}", "source merge policy")
    end

    def verify_runner_planning_jobs
      plan_runners_job = require_job(@workflow, "plan-runners")
      require_value(plan_runners_job.fetch("if"), SOURCE_ENABLED_EXPRESSION, "release runner routing gate")

      watch_job = require_job(@workflow, "watch-build-queue")
      require_value(watch_job.fetch("needs"), %w[meta plan-runners], "watch build queue needs")
      require_value(watch_job.dig("permissions", "actions"), "write", "watch build queue actions permission")
    end

    def verify_meta_job
      meta_job = require_job(@workflow, "meta")
      meta_steps = meta_job.fetch("steps")

      require_value(meta_job.fetch("if"), SOURCE_ENABLED_EXPRESSION, "release metadata gate")
      require_named_engine_checkout(meta_steps, "metadata")

      metadata_step = require_step_by_name(meta_steps, "Compute release metadata", "meta")
      require_value(
        metadata_step.dig("env", "RELEASE_TRACK"),
        "${{ needs.source.outputs.release_track }}",
        "resolved metadata release track"
      )
      verify_local_metadata_engine(metadata_step)

      verify_metadata_normalization(meta_job, meta_steps)
    end

    def verify_metadata_normalization(meta_job, meta_steps)
      normalization = require_step_by_name(meta_steps, "Normalize release metadata", "meta")
      run_script = normalization.fetch("run")

      require_value(normalization.fetch("id"), "normalize", "metadata normalization identifier")
      require_value(normalization.fetch("shell"), "bash", "metadata normalization shell")
      require_value(normalization.dig("env", "RELEASE_TAG"), "${{ steps.meta.outputs.release_tag }}", "metadata release tag input")
      require_value(normalization.dig("env", "LEGACY_TAG"), "${{ steps.meta.outputs.tag }}", "legacy metadata tag input")
      require_value(
        normalization.dig("env", "ARTIFACT_VERSION"),
        "${{ steps.meta.outputs.artifact_version }}",
        "metadata artifact version input"
      )
      require_includes(
        run_script,
        'release_tag="${RELEASE_TAG:-${LEGACY_TAG:-}}"',
        "metadata normalization does not prefer the explicit release tag"
      )
      require_includes(
        run_script,
        'artifact_version="${ARTIFACT_VERSION:-${release_tag//+/-}}"',
        "metadata normalization does not derive a safe legacy artifact version"
      )

      require_value(meta_job.dig("outputs", "tag"), "${{ steps.normalize.outputs.release_tag }}", "legacy metadata tag fallback")
      require_value(meta_job.dig("outputs", "release_tag"), "${{ steps.normalize.outputs.release_tag }}", "legacy release tag fallback")
      require_value(
        meta_job.dig("outputs", "artifact_version"),
        "${{ steps.normalize.outputs.artifact_version }}",
        "legacy artifact version fallback"
      )
    end

    def setup_metadata_sandbox(directory)
      File.symlink(@repository_root, File.join(directory, ENGINE_PATH))
      FileUtils.cp(File.join(@repository_root, "bootstrap.mk"), directory)
      File.write(
        File.join(directory, "Makefile"),
        "SWIFT_MK_MODULES := swift-release.mk\ninclude bootstrap.mk\n"
      )

      tools_path = File.join(directory, "tools")
      FileUtils.mkdir_p(tools_path)
      write_executable(File.join(tools_path, "gh"), NETWORK_STUB_SCRIPT)
      write_executable(File.join(tools_path, "curl"), NETWORK_STUB_SCRIPT)
      write_executable(File.join(directory, "swift-mk"), SWIFT_MK_STUB_SCRIPT)
    end

    def metadata_sandbox_env(directory, metadata_step)
      tools_path = File.join(directory, "tools")
      environment = {
        "GITHUB_OUTPUT" => File.join(directory, "output"),
        "NETWORK_LOG" => File.join(directory, "network.log"),
        "PATH" => "#{tools_path}:#{ENV.fetch("PATH")}",
        "RELEASE_TRACK" => "prerelease",
        "SWIFT_MK_BIN" => File.join(directory, "swift-mk")
      }
      local_engine = metadata_step.fetch("env", {})["SWIFT_MK_DEV_DIR"]
      return environment if local_engine.nil?

      environment.merge("SWIFT_MK_DEV_DIR" => local_engine)
    end

    def verify_local_metadata_engine(metadata_step)
      Dir.mktmpdir("swift-makefile-release-meta-") do |directory|
        setup_metadata_sandbox(directory)
        environment = metadata_sandbox_env(directory, metadata_step)

        _, stderr, status = Open3.capture3(environment, "make", "release-meta", chdir: directory)
        fail_contract("metadata bootstrap failed:\n#{stderr}") unless status.success?

        network_log = environment.fetch("NETWORK_LOG")
        fail_contract("metadata bootstrap used a network fetch") if File.exist?(network_log)

        output = File.read(environment.fetch("GITHUB_OUTPUT"))
        require_includes(output, "release_track=prerelease", "metadata bootstrap did not execute release-meta")
      end
    end

    # Build notarizes, staples, and refreshes checksums.txt on the same macOS
    # runner before uploading the stapled artifact.
    def verify_build_job
      require_value(@workflow.dig("jobs", "notarize"), nil, "separate notarize job")

      build_job = require_job(@workflow, "build")
      build_steps = build_job.fetch("steps")

      require_source_checkout(build_steps, "build")
      engine_checkout_index = require_named_engine_checkout(build_steps, "build")
      release_build_index = require_step_index(build_steps, "Build release artifacts", "build")
      staple_index = require_step_index(build_steps, "Notarize and staple", "build")
      refresh_index = require_checksum_step(
        build_steps,
        step_name: "Refresh release checksums",
        mode: "refresh",
        label: "checksum refresh"
      )
      upload_index = require_artifact_step_index(
        build_steps,
        UPLOAD_ARTIFACT_ACTION,
        STAPLED_ARTIFACT_NAME,
        "stapled artifact upload is missing"
      )

      require_order(release_build_index, engine_checkout_index, "build engine checkout runs before release-build")
      require_order(release_build_index, staple_index, "notarization runs before release-build")
      require_order(staple_index, refresh_index, "checksum refresh runs before stapling")
      require_order(refresh_index, upload_index, "checksum refresh runs after the stapled upload")
    end

    # Publish verifies checksums.txt after downloading the stapled artifact and
    # before creating the GitHub release.
    def verify_publish_job
      publish_job = require_job(@workflow, "publish")
      publish_steps = publish_job.fetch("steps")

      require_value(publish_job.fetch("needs"), %w[meta build], "publish needs")
      source_checkout_index = require_source_checkout(publish_steps, "publish")
      engine_checkout_index = require_named_engine_checkout(publish_steps, "publish")
      download_index = require_artifact_step_index(
        publish_steps,
        DOWNLOAD_ARTIFACT_ACTION,
        STAPLED_ARTIFACT_NAME,
        "publish does not download the stapled artifact"
      )
      verify_index = require_checksum_step(
        publish_steps,
        step_name: "Verify release checksums",
        mode: "verify",
        label: "checksum verification"
      )
      publish_release_index = require_step_index(publish_steps, "Publish release", "publish")

      require_order(source_checkout_index, engine_checkout_index, "publish source checkout runs after the engine checkout")
      require_order(download_index, verify_index, "checksum verification runs before the stapled download")
      require_order(verify_index, publish_release_index, "checksum verification runs after publishing")

      publish_step = publish_steps.fetch(publish_release_index)
      require_value(publish_step.dig("env", "RELEASE_SOURCE_SHA"), SOURCE_SHA_EXPRESSION, "publish source SHA")
      require_value(publish_step.dig("env", "RELEASE_TRACK"), RELEASE_TRACK_EXPRESSION, "publish release track")
    end

    def verify_post_publish_job
      require_value(@workflow.dig("jobs", "smoke"), nil, "separate smoke job")

      job = require_job(@workflow, "post-publish")
      steps = job.fetch("steps")

      require_value(job.fetch("name"), "Post-publish", "post-publish job name")
      require_value(job.fetch("needs"), %w[meta publish plan-runners], "post-publish needs")
      require_value(
        job.fetch("if"),
        "${{ !inputs.ephemeral && (inputs.smoke-asset != '' || inputs.post-publish-command != '') }}",
        "post-publish gate"
      )
      require_value(job.fetch("runs-on"), "${{ needs.plan-runners.outputs.build_label }}", "post-publish runner")
      require_value(job.fetch("timeout-minutes"), "${{ inputs.post-publish-timeout-minutes }}", "post-publish timeout")

      require_source_checkout(steps, "post-publish")
      verify_published_release_step(steps)
      verify_post_publish_command_steps(steps)
    end

    def verify_published_release_step(steps)
      step = require_step_by_name(steps, "Verify published release", "post-publish")
      require_value(step.fetch("if"), "${{ inputs.smoke-asset != '' }}", "release verification gate")
      require_value(step.dig("env", "RELEASE_TAG"), RELEASE_TAG_EXPRESSION, "release verification tag")
      require_includes(
        step.fetch("run"),
        '"${SWIFT_MK_BIN}" "${verify_args[@]}"',
        "release verification ignores SWIFT_MK_BIN"
      )
    end

    def verify_post_publish_command_steps(steps)
      setup_node = require_step_by_action(steps, SETUP_NODE_ACTION, "post-publish node setup")
      require_value(
        setup_node.fetch("if"),
        "${{ inputs.post-publish-command != '' && inputs.post-publish-node-version != '' }}",
        "post-publish node gate"
      )

      command_step = require_step_by_name(steps, "Run the consumer's post-publish command", "post-publish")
      require_value(command_step.fetch("if"), "${{ inputs.post-publish-command != '' }}", "post-publish command gate")
      require_value(
        command_step.fetch("working-directory"),
        "${{ inputs.post-publish-working-directory || github.workspace }}",
        "post-publish working directory"
      )
      require_value(command_step.dig("env", "RELEASE_TAG"), RELEASE_TAG_EXPRESSION, "post-publish release tag")
      require_value(command_step.dig("env", "RELEASE_TRACK"), RELEASE_TRACK_EXPRESSION, "post-publish release track")
      POST_PUBLISH_SECRETS.each do |name|
        require_value(command_step.dig("env", name), "${{ secrets.#{name} }}", "#{name} mapping")
      end
      require_includes(
        command_step.fetch("run"),
        'bash -eo pipefail -c "${POST_PUBLISH_COMMAND}"',
        "post-publish command does not preserve shell failures"
      )
    end

    def verify_caller_workflow
      caller_path = File.join(@repository_root, ".github/workflows/release.yml")
      caller_workflow = YAML.load_file(caller_path)
      caller_triggers = triggers_for(caller_workflow)
      dispatch_inputs = caller_triggers.dig("workflow_dispatch", "inputs")
      require_present(dispatch_inputs, "caller workflow_dispatch inputs are missing")

      require_value(dispatch_inputs.keys.sort, EXPECTED_DISPATCH_INPUTS, "stable promotion inputs")
      require_value(dispatch_inputs.dig("release-track", "default"), "stable", "manual release track default")
      require_value(dispatch_inputs.dig("release-track", "type"), "choice", "manual release track type")
      require_value(dispatch_inputs.dig("release-track", "options"), %w[stable prerelease], "manual release track options")

      release_job = require_job(caller_workflow, "release")
      require_value(release_job.dig("with", "release-track"), CALLER_RELEASE_TRACK_EXPRESSION, "caller release track selection")
      require_value(release_job.dig("with", "release-on-merge"), "stable", "caller release on merge policy")
    end

    def verify_release_makefile
      release_makefile = File.read(File.join(@repository_root, "swift-release.mk"))
      RELEASE_MAKEFILE_MARKERS.each do |snippet, message|
        require_includes(release_makefile, snippet, message)
      end
    end
  end
end

ReleaseWorkflowContract::Verifier.run(ARGV) if $PROGRAM_NAME == __FILE__
