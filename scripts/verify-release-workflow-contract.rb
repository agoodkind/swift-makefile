#!/usr/bin/env ruby

require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

workflow_path = ARGV.fetch(0)
workflow = YAML.load_file(workflow_path)
repository_root = File.expand_path(File.dirname(File.dirname(File.dirname(workflow_path))))
triggers = workflow["on"]
if triggers.nil?
    triggers = workflow.fetch(true)
end

def require_value(actual, expected, label)
    return if actual == expected

    abort "release workflow contract: #{label} was #{actual.inspect}, expected #{expected.inspect}"
end

def find_step(steps, name)
    steps.find { |step| step["name"] == name }
end

def write_executable(path, contents)
    File.write(path, contents)
    File.chmod(0o755, path)
end

def verify_local_metadata_engine(repository_root, metadata_step)
    Dir.mktmpdir("swift-makefile-release-meta-") do |directory|
        engine_path = File.join(directory, ".swift-makefile")
        File.symlink(repository_root, engine_path)
        FileUtils.cp(File.join(repository_root, "bootstrap.mk"), directory)
        File.write(
            File.join(directory, "Makefile"),
            "SWIFT_MK_MODULES := swift-release.mk\ninclude bootstrap.mk\n",
        )

        tools_path = File.join(directory, "tools")
        FileUtils.mkdir_p(tools_path)
        network_log = File.join(directory, "network.log")
        network_tool = <<~'SCRIPT'
            #!/usr/bin/env bash
            set -euo pipefail

            printf '%s\n' "$0" >> "${NETWORK_LOG}"
            exit 127
        SCRIPT
        write_executable(File.join(tools_path, "gh"), network_tool)
        write_executable(File.join(tools_path, "curl"), network_tool)

        swift_mk_path = File.join(directory, "swift-mk")
        swift_mk = <<~'SCRIPT'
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
        write_executable(swift_mk_path, swift_mk)

        output_path = File.join(directory, "output")
        environment = {
            "GITHUB_OUTPUT" => output_path,
            "NETWORK_LOG" => network_log,
            "PATH" => "#{tools_path}:#{ENV.fetch("PATH")}",
            "RELEASE_TRACK" => "prerelease",
            "SWIFT_MK_BIN" => swift_mk_path,
        }
        local_engine = metadata_step.fetch("env", {})["SWIFT_MK_DEV_DIR"]
        environment["SWIFT_MK_DEV_DIR"] = local_engine unless local_engine.nil?

        _, stderr, status = Open3.capture3(
            environment,
            "make",
            "release-meta",
            chdir: directory,
        )
        abort "release workflow contract: metadata bootstrap failed:\n#{stderr}" unless status.success?
        abort "release workflow contract: metadata bootstrap used a network fetch" if File.exist?(network_log)

        output = File.read(output_path)
        abort "release workflow contract: metadata bootstrap did not execute release-meta" unless
          output.include?("release_track=prerelease")
    end
end

expected_outputs = [
    "release-tag",
    "release-track",
    "source-sha",
    "artifact-version",
    "build-version",
    "marketing-version",
]
actual_outputs = triggers.dig("workflow_call", "outputs").keys.sort
require_value(actual_outputs, expected_outputs.sort, "reusable workflow outputs")

workflow_inputs = triggers.dig("workflow_call", "inputs")
release_track_input = workflow_inputs.fetch("release-track")
require_value(release_track_input["default"], "", "legacy release track default")
require_value(release_track_input["required"], nil, "legacy release track requirement")
release_on_merge_input = workflow_inputs.fetch("release-on-merge")
require_value(release_on_merge_input["default"], "manual", "release on merge default")
require_value(release_on_merge_input["required"], nil, "release on merge requirement")
allow_source_sha_input = workflow_inputs.fetch("allow-source-sha")
require_value(allow_source_sha_input["default"], false, "legacy source SHA acknowledgement default")
require_value(allow_source_sha_input["required"], nil, "legacy source SHA acknowledgement requirement")

require_value(workflow.dig("concurrency", "group"), "release-${{ github.repository }}", "concurrency group")
require_value(workflow.dig("concurrency", "cancel-in-progress"), false, "concurrency cancellation")

source_job = workflow.dig("jobs", "source")
require_value(source_job.dig("outputs", "enabled"), "${{ steps.resolve.outputs.enabled }}", "source enabled output")
require_value(source_job.dig("outputs", "release_track"), "${{ steps.resolve.outputs.release_track }}", "source release track output")
source_checkout = source_job.fetch("steps").find { |step| step["uses"] == "actions/checkout@v7" }
require_value(source_checkout.dig("with", "repository"), "${{ job.workflow_repository }}", "source resolver repository")
require_value(source_checkout.dig("with", "ref"), "${{ job.workflow_sha }}", "source resolver revision")
require_value(source_checkout.dig("with", "path"), ".swift-makefile", "source resolver path")
source_step = find_step(source_job.fetch("steps"), "Resolve source")
require_value(
  source_step.fetch("run"),
  "bash .swift-makefile/.github/actions/resolve-release-source/resolve.sh",
  "source resolver"
)
require_value(source_step.dig("env", "RELEASE_ON_MERGE"), "${{ inputs.release-on-merge }}", "source merge policy")

plan_runners_job = workflow.dig("jobs", "plan-runners")
require_value(plan_runners_job.fetch("if"), "${{ needs.source.outputs.enabled == 'true' }}", "release runner routing gate")
require_value(workflow_inputs.dig("pool-queue-timeout-seconds", "default"), 180, "pool queue timeout default")

watch_build_queue_job = workflow.dig("jobs", "watch-build-queue")
require_value(watch_build_queue_job.fetch("needs"), ["meta", "plan-runners"], "watch build queue needs")
require_value(watch_build_queue_job.dig("permissions", "actions"), "write", "watch build queue actions permission")

meta_job = workflow.dig("jobs", "meta")
require_value(meta_job.fetch("if"), "${{ needs.source.outputs.enabled == 'true' }}", "release metadata gate")
meta_engine_checkout = find_step(meta_job.fetch("steps"), "Check out the swift-makefile engine")
require_value(meta_engine_checkout.fetch("uses"), "actions/checkout@v7", "metadata engine checkout action")
require_value(meta_engine_checkout.dig("with", "repository"), "${{ job.workflow_repository }}", "metadata engine repository")
require_value(meta_engine_checkout.dig("with", "ref"), "${{ job.workflow_sha }}", "metadata engine revision")
require_value(meta_engine_checkout.dig("with", "path"), ".swift-makefile", "metadata engine path")
metadata_step = find_step(meta_job.fetch("steps"), "Compute release metadata")
require_value(metadata_step.dig("env", "RELEASE_TRACK"), "${{ needs.source.outputs.release_track }}", "resolved metadata release track")
verify_local_metadata_engine(repository_root, metadata_step)
workflow_source = File.read(workflow_path)
abort "release workflow contract: unsupported expression replace is present" if workflow_source.include?("replace(")
metadata_normalization = find_step(meta_job.fetch("steps"), "Normalize release metadata")
require_value(metadata_normalization.fetch("id"), "normalize", "metadata normalization identifier")
require_value(metadata_normalization.fetch("shell"), "bash", "metadata normalization shell")
require_value(metadata_normalization.dig("env", "RELEASE_TAG"), "${{ steps.meta.outputs.release_tag }}", "metadata release tag input")
require_value(metadata_normalization.dig("env", "LEGACY_TAG"), "${{ steps.meta.outputs.tag }}", "legacy metadata tag input")
require_value(metadata_normalization.dig("env", "ARTIFACT_VERSION"), "${{ steps.meta.outputs.artifact_version }}", "metadata artifact version input")
abort "release workflow contract: metadata normalization does not prefer the explicit release tag" unless
  metadata_normalization.fetch("run").include?('release_tag="${RELEASE_TAG:-${LEGACY_TAG:-}}"')
abort "release workflow contract: metadata normalization does not derive a safe legacy artifact version" unless
  metadata_normalization.fetch("run").include?('artifact_version="${ARTIFACT_VERSION:-${release_tag//+/-}}"')
require_value(meta_job.dig("outputs", "tag"), "${{ steps.normalize.outputs.release_tag }}", "legacy metadata tag fallback")
require_value(meta_job.dig("outputs", "release_tag"), "${{ steps.normalize.outputs.release_tag }}", "legacy release tag fallback")
require_value(meta_job.dig("outputs", "artifact_version"), "${{ steps.normalize.outputs.artifact_version }}", "legacy artifact version fallback")

build_job = workflow.dig("jobs", "build")
build_checkout = build_job.fetch("steps").find { |step| step["uses"] == "actions/checkout@v7" }
require_value(build_checkout.dig("with", "ref"), "${{ needs.meta.outputs.source_sha }}", "build source checkout")

publish_job = workflow.dig("jobs", "publish")
publish_checkout = publish_job.fetch("steps").find { |step| step["uses"] == "actions/checkout@v7" }
require_value(publish_checkout.dig("with", "ref"), "${{ needs.meta.outputs.source_sha }}", "publish source checkout")
publish_step = find_step(publish_job.fetch("steps"), "Publish release")
require_value(publish_step.dig("env", "RELEASE_SOURCE_SHA"), "${{ needs.meta.outputs.source_sha }}", "publish source SHA")
require_value(publish_step.dig("env", "RELEASE_TRACK"), "${{ needs.meta.outputs.release_track }}", "publish release track")

def step_index(steps, name, label)
    index = steps.index { |step| step["name"] == name }
    abort "release workflow contract: #{label} step #{name.inspect} is missing" if index.nil?

    index
end

def require_engine_checkout(steps, label)
    checkout = find_step(steps, "Check out the swift-makefile engine")
    abort "release workflow contract: #{label} engine checkout is missing" if checkout.nil?
    require_value(checkout.fetch("uses"), "actions/checkout@v7", "#{label} engine checkout action")
    require_value(checkout.dig("with", "repository"), "${{ job.workflow_repository }}", "#{label} engine repository")
    require_value(checkout.dig("with", "ref"), "${{ job.workflow_sha }}", "#{label} engine revision")
    require_value(checkout.dig("with", "path"), ".swift-makefile", "#{label} engine path")
end

# Build notarizes, staples, and refreshes checksums.txt on the same macOS
# runner before uploading the stapled artifact. Publish verifies checksums.txt
# after downloading that artifact and before creating the release.
checksum_script = ".swift-makefile/scripts/release-checksums.sh"
require_value(workflow.dig("jobs", "notarize"), nil, "separate notarize job")
build_steps = build_job.fetch("steps")
require_engine_checkout(build_steps, "build")
release_build_index = step_index(build_steps, "Build release artifacts", "build")
build_engine_checkout_index = step_index(build_steps, "Check out the swift-makefile engine", "build")
abort "release workflow contract: build engine checkout runs before release-build" unless
  release_build_index < build_engine_checkout_index
staple_index = step_index(build_steps, "Notarize and staple", "build")
refresh_index = step_index(build_steps, "Refresh release checksums", "build")
stapled_upload_index = build_steps.index do |step|
    step["uses"] == "actions/upload-artifact@v7" &&
        step.dig("with", "name") == "release-dist-stapled-${{ needs.meta.outputs.tag }}"
end
abort "release workflow contract: stapled artifact upload is missing" if stapled_upload_index.nil?
abort "release workflow contract: notarization runs before release-build" unless
  release_build_index < staple_index
abort "release workflow contract: checksum refresh runs before stapling" unless staple_index < refresh_index
abort "release workflow contract: checksum refresh runs after the stapled upload" unless
  refresh_index < stapled_upload_index
refresh_step = build_steps[refresh_index]
require_value(refresh_step["if"], nil, "checksum refresh gate")
require_value(
    refresh_step.fetch("run"),
    "bash #{checksum_script} refresh \"${DIST_DIR}\"",
    "checksum refresh command",
)
require_value(refresh_step.dig("env", "DIST_DIR"), "${{ inputs.dist-dir }}", "checksum refresh dist folder")

require_value(publish_job.fetch("needs"), ["meta", "build"], "publish needs")
publish_steps = publish_job.fetch("steps")
require_engine_checkout(publish_steps, "publish")
publish_source_checkout_index = publish_steps.index(publish_checkout)
publish_engine_checkout_index = step_index(publish_steps, "Check out the swift-makefile engine", "publish")
abort "release workflow contract: publish source checkout runs after the engine checkout" unless
  publish_source_checkout_index < publish_engine_checkout_index
publish_download_index = publish_steps.index do |step|
    step["uses"] == "actions/download-artifact@v8" &&
        step.dig("with", "name") == "release-dist-stapled-${{ needs.meta.outputs.tag }}"
end
abort "release workflow contract: publish does not download the stapled artifact" if publish_download_index.nil?
verify_index = step_index(publish_steps, "Verify release checksums", "publish")
publish_release_index = step_index(publish_steps, "Publish release", "publish")
abort "release workflow contract: checksum verification runs before the stapled download" unless
  publish_download_index < verify_index
abort "release workflow contract: checksum verification runs after publishing" unless
  verify_index < publish_release_index
verify_step = publish_steps[verify_index]
require_value(verify_step["if"], nil, "checksum verification gate")
require_value(
    verify_step.fetch("run"),
    "bash #{checksum_script} verify \"${DIST_DIR}\"",
    "checksum verification command",
)
require_value(verify_step.dig("env", "DIST_DIR"), "${{ inputs.dist-dir }}", "checksum verification dist folder")

post_publish_inputs = {
    "post-publish-command" => "",
    "post-publish-working-directory" => "",
    "post-publish-node-version" => "",
    "post-publish-timeout-minutes" => 45,
}
post_publish_inputs.each do |name, default|
    require_value(workflow_inputs.dig(name, "default"), default, "#{name} default")
end

post_publish_secrets = triggers.dig("workflow_call", "secrets")
expected_post_publish_secrets = (1..4).map { |index| "POST_PUBLISH_SECRET_#{index}" }
expected_post_publish_secrets.each do |name|
    require_value(post_publish_secrets.dig(name, "required"), false, "#{name} requirement")
end

post_publish_job = workflow.dig("jobs", "post-publish")
require_value(post_publish_job.fetch("name"), "Post-publish", "post-publish job name")
require_value(post_publish_job.fetch("needs"), ["meta", "publish", "plan-runners"], "post-publish needs")
require_value(
    post_publish_job.fetch("if"),
    "${{ !inputs.ephemeral && (inputs.smoke-asset != '' || inputs.post-publish-command != '') }}",
    "post-publish gate",
)
require_value(
    post_publish_job.fetch("runs-on"),
    "${{ needs.plan-runners.outputs.build_label }}",
    "post-publish runner",
)
require_value(
    post_publish_job.fetch("timeout-minutes"),
    "${{ inputs.post-publish-timeout-minutes }}",
    "post-publish timeout",
)
post_publish_steps = post_publish_job.fetch("steps")
post_publish_checkout = post_publish_steps.find { |step| step["uses"] == "actions/checkout@v7" }
require_value(
    post_publish_checkout.dig("with", "ref"),
    "${{ needs.meta.outputs.source_sha }}",
    "post-publish source checkout",
)
verify_release_step = find_step(post_publish_steps, "Verify published release")
require_value(verify_release_step.fetch("if"), "${{ inputs.smoke-asset != '' }}", "release verification gate")
require_value(
    verify_release_step.dig("env", "RELEASE_TAG"),
    "${{ needs.meta.outputs.release_tag }}",
    "release verification tag",
)
abort "release workflow contract: release verification ignores SWIFT_MK_BIN" unless
  verify_release_step.fetch("run").include?('"${SWIFT_MK_BIN}" "${verify_args[@]}"')
setup_node_step = post_publish_steps.find { |step| step["uses"] == "actions/setup-node@v7" }
require_value(
    setup_node_step.fetch("if"),
    "${{ inputs.post-publish-command != '' && inputs.post-publish-node-version != '' }}",
    "post-publish node gate",
)
post_publish_step = find_step(post_publish_steps, "Run the consumer's post-publish command")
require_value(post_publish_step.fetch("if"), "${{ inputs.post-publish-command != '' }}", "post-publish command gate")
require_value(
    post_publish_step.fetch("working-directory"),
    "${{ inputs.post-publish-working-directory || github.workspace }}",
    "post-publish working directory",
)
require_value(
    post_publish_step.dig("env", "RELEASE_TAG"),
    "${{ needs.meta.outputs.release_tag }}",
    "post-publish release tag",
)
require_value(
    post_publish_step.dig("env", "RELEASE_TRACK"),
    "${{ needs.meta.outputs.release_track }}",
    "post-publish release track",
)
expected_post_publish_secrets.each do |name|
    require_value(post_publish_step.dig("env", name), "${{ secrets.#{name} }}", "#{name} mapping")
end
abort "release workflow contract: post-publish command does not preserve shell failures" unless
  post_publish_step.fetch("run").include?('bash -eo pipefail -c "${POST_PUBLISH_COMMAND}"')
require_value(workflow.dig("jobs", "smoke"), nil, "separate smoke job")

caller_path = File.join(repository_root, ".github/workflows/release.yml")
caller = YAML.load_file(caller_path)
caller_triggers = caller["on"] || caller.fetch(true)
dispatch_inputs = caller_triggers.dig("workflow_dispatch", "inputs")
expected_dispatch_inputs = [
    "allow-source-sha",
    "candidate-asset-pattern",
    "candidate-tag",
    "release-track",
    "source-sha",
]
require_value(dispatch_inputs.keys.sort, expected_dispatch_inputs.sort, "stable promotion inputs")
require_value(dispatch_inputs.dig("release-track", "default"), "stable", "manual release track default")
require_value(dispatch_inputs.dig("release-track", "type"), "choice", "manual release track type")
require_value(dispatch_inputs.dig("release-track", "options"), ["stable", "prerelease"], "manual release track options")
release_job = caller.dig("jobs", "release")
require_value(
    release_job.dig("with", "release-track"),
    "${{ github.event_name == 'pull_request' && 'prerelease' || github.event_name == 'workflow_dispatch' && inputs.release-track || '' }}",
    "caller release track selection",
)
require_value(release_job.dig("with", "release-on-merge"), "stable", "caller release on merge policy")

release_makefile_path = File.join(repository_root, "swift-release.mk")
release_makefile = File.read(release_makefile_path)
abort "release workflow contract: pre-release publishing flag is missing" unless
  release_makefile.include?("prerelease_arg=\"--prerelease\"")
abort "release workflow contract: legacy release publishing is missing" unless
  release_makefile.include?('if [ -n "$${RELEASE_TRACK:-}" ]')
abort "release workflow contract: publish source SHA is missing" unless
  release_makefile.include?("RELEASE_SOURCE_SHA:-$${GITHUB_SHA")
