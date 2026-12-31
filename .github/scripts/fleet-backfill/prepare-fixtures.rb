# Render Helm overrides and the console's connection settings from the same two images.
require "json"
require "yaml"

def image_parts(variable)
  image = ENV.fetch(variable, "")
  repository, _, tag = image.rpartition(":")
  version = /\A(\d+)\.(\d+)(?:\.\d+)?(?:-[\w.-]+)?\z/.match(tag)
  unless repository.match?(%r{\A[a-z0-9][a-z0-9._:/-]*\z}) && version
    abort "#{variable} must be a repository and numeric version tag, for example registry/project/image:2.19.1"
  end
  [repository, tag, "#{version[1]}.#{version[2]}"]
end

abort "Set search_fixtures to true to use source_image and target_image" unless ENV.fetch("SEARCH_FIXTURES") == "true"
test = ENV.fetch("FLEET_TEST_ID")
abort "Invalid fixture test ID" unless test.match?(/\A[a-z0-9](?:[a-z0-9-]{0,29}[a-z0-9])?\z/)
source_repo, source_tag, source_version = image_parts("SOURCE_IMAGE")
target_repo, target_tag, target_version = image_parts("TARGET_IMAGE")

# Helm replaces lists of containers. Keep the chart's commands, mounts and nginx
# image, and run its Elasticsearch plugin and keystore helpers with the selected build.
chart = YAML.safe_load(File.read("deployment/k8s/charts/aggregates/testClusters/valuesEks.yaml"))
source = chart.fetch("source")
original_image = "#{source.fetch("image")}:#{source.fetch("imageTag")}"
helpers = source.slice("extraInitContainers", "extraContainers")
helpers.each_value do |containers|
  containers.each do |container|
    container["image"] = "#{source_repo}:#{source_tag}" if container.fetch("image") == original_image
  end
end
values = {
  source: helpers.merge(image: source_repo, imageTag: source_tag, esMajorVersion: source_version.split(".").first),
  target: { image: { repository: target_repo, tag: target_tag } }
}

maps = { "source" => "ES_#{source_version}", "target" => "OS_#{target_version}" }.map do |role, version|
  config = { endpoint: "http://#{test}-#{role}-master-headless:9200", no_auth: nil, allow_insecure: true, version: version }
  { apiVersion: "v1", kind: "ConfigMap", metadata: { name: "#{role}-#{test}-migration-config", namespace: "ma" },
    data: { "cluster-config" => JSON.generate(config) } }
end

output = ENV.fetch("RUNNER_TEMP")
File.write(File.join(output, "search-cluster-values.json"), JSON.generate(values))
File.write(File.join(output, "search-cluster-configmaps.json"), JSON.generate(apiVersion: "v1", kind: "List", items: maps))
puts "Configured #{test} with Elasticsearch #{source_tag} and OpenSearch #{target_tag}."
