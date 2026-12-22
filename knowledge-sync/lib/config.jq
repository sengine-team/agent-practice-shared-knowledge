# Keep values and provenance together until the final projection.
def expect($condition; $message): if $condition then . else error($message) end;
def fields($allowed; $context):
  expect(type == "object"; $context + " must be an object")
  | (keys_unsorted - $allowed) as $extra
  | expect($extra == []; $context + " has an unknown key: " + ($extra[0] // ""));
def text_value: type == "string" and length > 0 and (test("[[:cntrl:]]") | not);
def optional($key; predicate):
  expect((has($key) | not) or (.[$key] | predicate); "invalid " + $key);
def endpoint:
  text_value and test("^https?://[^/@?#[:space:]]+(/[^?#[:space:]]*)?$");
def git_branch: text_value and (startswith("-") | not) and . != "HEAD" and . != "@";
def remote_name: text_value and test("^[A-Za-z0-9][A-Za-z0-9._-]*$");
def mode: IN("off","manual","on-write");
def machine: text_value and test("^[A-Za-z0-9][A-Za-z0-9.-]*$");
def settings:
  fields(["version","facts_repo","host","branch","sync","semantic"]; "config")
  | expect(.version == 1; "version must be 1")
  | optional("facts_repo"; text_value) | optional("host"; machine) | optional("branch"; git_branch)
  | optional("sync"; type == "object") | optional("semantic"; type == "object")
  | .sync |= ((. // {}) | fields(["mode","remote","transport"]; "sync")
    | optional("mode"; mode) | optional("remote"; remote_name)
    | optional("transport"; IN("hosted","managed")))
  | .semantic |= ((. // {}) | fields(["enabled","url"]; "semantic")
    | optional("enabled"; type == "boolean") | optional("url"; endpoint)
    | expect(.enabled != true or has("url"); "semantic.enabled requires semantic.url"));
def setting($flag; $envName; $file; $default):
  if $flag != "" and ($ARGS.named | has($flag)) then {value:$ARGS.named[$flag], source:("--" + $flag)}
  elif $envName != "" and (env[$envName] // "") != "" then {value:env[$envName],source:$envName}
  elif $file != null then {value:$file,source:"config"}
  else {value:$default,source:"default"} end;
def absolute($base): if startswith("/") then . else $base + "/" + . end;

(if $exists then $settings | expect(length == 1; "expected one JSON object") | .[0] else null end) as $document
| (if $exists then $document | settings else {version:1,sync:{},semantic:{}} end) as $c
| "agent-knowledge/facts" as $defaultRepo
| setting("repo"; "KNOWLEDGE_REPO"; $c.facts_repo; $defaultRepo) as $repo
| setting(""; "KNOWLEDGE_HOSTNAME"; $c.host; $hostDefault) as $host
| setting("branch"; ""; $c.branch; "main") as $branch
| setting("sync"; ""; $c.sync.mode; "off") as $mode
| setting("remote"; ""; $c.sync.remote; "origin") as $remote
| setting("transport"; ""; $c.sync.transport; "hosted") as $transport
| (if env | has("KNOWLEDGE_SEMANTIC_URL") then
     {value:env.KNOWLEDGE_SEMANTIC_URL,source:"KNOWLEDGE_SEMANTIC_URL"}
   else setting(""; ""; $c.semantic.url; "") end) as $url
| (if $url.source == "KNOWLEDGE_SEMANTIC_URL" then
     {value:($url.value != ""),source:$url.source}
   else setting(""; ""; $c.semantic.enabled; false) end) as $enabled
| expect(($repo.value | text_value); "facts_repo must be a nonempty path")
| expect(($host.value | machine); "invalid host label")
| expect(($branch.value | git_branch); "invalid branch")
| expect(($mode.value | mode); "invalid sync mode")
| expect(($remote.value | remote_name); "invalid sync remote")
| expect(($transport.value | IN("hosted","managed")); "--transport must be hosted or managed")
| expect($url.value == "" or ($url.value | endpoint); "invalid semantic URL")
| expect(($dataRoot | startswith("/")); "XDG_DATA_HOME must be absolute")
| {version:1,config_path:$path,config_exists:$exists,
   facts_repo:($repo.value | absolute(if $repo.source == "default" or $repo.source == "config" then $dataRoot else $cwd end)),
   host:$host.value,branch:$branch.value,sync:{mode:$mode.value,remote:$remote.value,transport:$transport.value},
   semantic:{enabled:$enabled.value,url:$url.value},
   sources:{facts_repo:$repo.source,host:$host.source,branch:$branch.source,
            "sync.mode":$mode.source,"sync.remote":$remote.source,"sync.transport":$transport.source,
            "semantic.enabled":$enabled.source,"semantic.url":$url.source}}

| if $target != "" then
    . + {config_target:$target, document:$document,
         stored_facts_repo:(if $exists then ($c.facts_repo // $defaultRepo | absolute($dataRoot)) else null end)}
  else . end
