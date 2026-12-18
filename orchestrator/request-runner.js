/**
 * Scriptable task for the workflow "Request GitLab Runner" (the only code in Aria Orchestrator).
 * ES5 only (Orchestrator runs Rhino).
 *
 * Workflow INPUTS (all string):
 *   action       "create" or "destroy"
 *   runnerName   unique name, lower-case letters, digits, hyphens
 *   projectId    numeric id of the GitLab project (create only)
 *   tags         comma-separated tags (create only, may be empty)
 *   description  optional (create only)
 * Workflow OUTPUT (string):  pipelineUrl
 * Scriptable task: tick all five inputs as IN and pipelineUrl as OUT.
 *
 * Configuration Element  GitLabRunner / Platform  with attributes:
 *   restHostName   string        name of the REST host that points at GitLab
 *   projectId      string        numeric id of the platform project (the repo that holds the pipeline)
 *   ref            string        protected branch, e.g. main
 *   triggerToken   SecureString  Settings > CI/CD > Pipeline trigger tokens
 *   readToken      SecureString  OPTIONAL. Project access token, role Reporter, scope read_api.
 *                                If set, the workflow waits for the pipeline and fails when it fails.
 *                                Leave the value empty to just start the pipeline and return.
 *
 * Nothing below logs the tokens or the request body.
 */

// ---- 1. Basic checks (the pipeline validates again; this just gives users a fast, clear error) ----
if (action !== "create" && action !== "destroy") {
    throw "action must be create or destroy";
}
if (!/^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$/.test(runnerName)) {
    throw "runnerName must be 1-40 characters: lower-case letters, digits, hyphens";
}
if (action === "create" && !/^[1-9][0-9]{0,9}$/.test(projectId)) {
    throw "projectId must be a numeric GitLab project id";
}

// ---- 2. Read the configuration element --------------------------------------------------------
var category = Server.getConfigurationElementCategoryWithPath("GitLabRunner");
if (category == null) { throw "Configuration category 'GitLabRunner' not found"; }
var element = null;
for (var i = 0; i < category.configurationElements.length; i++) {
    if (category.configurationElements[i].name == "Platform") { element = category.configurationElements[i]; }
}
if (element == null) { throw "Configuration element 'Platform' not found in 'GitLabRunner'"; }

function cfg(key, optional) {
    var a = element.getAttributeWithKey(key);
    var v = (a == null) ? null : a.value;
    if ((v == null || v === "") && !optional) { throw "Configuration attribute '" + key + "' is empty"; }
    return v;
}
var restHostName = cfg("restHostName");
var platformProjectId = cfg("projectId");
var ref = cfg("ref");
var triggerToken = cfg("triggerToken");
var readToken = cfg("readToken", true);

// ---- 3. Find the REST host ---------------------------------------------------------------------
var host = null;
var hosts = Server.findAllForType("REST:RESTHost");
for (var h = 0; h < hosts.length; h++) {
    if (hosts[h].name == restHostName) { host = hosts[h]; }
}
if (host == null) { throw "REST host '" + restHostName + "' not found"; }

// ---- 4. Trigger the pipeline -------------------------------------------------------------------
function field(k, v) { return encodeURIComponent(k) + "=" + encodeURIComponent(v); }
var form = [
    field("token", triggerToken),
    field("ref", ref),
    field("variables[ACTION]", action),
    field("variables[RUNNER_NAME]", runnerName)
];
if (action === "create") {
    form.push(field("variables[RUNNER_PROJECT_ID]", projectId));
    form.push(field("variables[RUNNER_TAGS]", tags ? tags : ""));
    form.push(field("variables[RUNNER_DESCRIPTION]", description ? description : ""));
}

var trigger = host.createRequest("POST", "/api/v4/projects/" + platformProjectId + "/trigger/pipeline", form.join("&"));
trigger.contentType = "application/x-www-form-urlencoded";
trigger.setHeader("Accept", "application/json");
var triggerResponse = trigger.execute();
if (triggerResponse.statusCode != 201) {
    // GitLab's error body does not contain the token.
    throw "GitLab refused the request (HTTP " + triggerResponse.statusCode + "): " +
          String(triggerResponse.contentAsString).substring(0, 300);
}
var pipeline = JSON.parse(triggerResponse.contentAsString);
pipelineUrl = pipeline.web_url;
System.log("Pipeline " + pipeline.id + " started for " + action + " " + runnerName + ": " + pipelineUrl);

// ---- 5. Optional: wait for the result so Service Broker shows success or failure ----------------
if (readToken) {
    var deadline = new Date().getTime() + 25 * 60 * 1000;
    var status = pipeline.status;
    while (status != "success" && status != "failed" && status != "canceled" && status != "skipped") {
        if (new Date().getTime() > deadline) { throw "Timed out waiting for the pipeline: " + pipelineUrl; }
        System.sleep(15000);
        var poll = host.createRequest("GET", "/api/v4/projects/" + platformProjectId + "/pipelines/" + pipeline.id, "");
        poll.setHeader("PRIVATE-TOKEN", readToken);
        var pollResponse = poll.execute();
        if (pollResponse.statusCode == 200) {
            status = JSON.parse(pollResponse.contentAsString).status;
        } else if (pollResponse.statusCode < 500 && pollResponse.statusCode != 429) {
            throw "Cannot read the pipeline status (HTTP " + pollResponse.statusCode + "): " + pipelineUrl;
        }
    }
    if (status != "success") { throw "Pipeline finished with status '" + status + "': " + pipelineUrl; }
    System.log("Pipeline finished: success");
}
