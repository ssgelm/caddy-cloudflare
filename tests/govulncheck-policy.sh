#!/bin/sh
# Run govulncheck at symbol level and fail only for applicable findings with a fix.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# JSON mode returns success for vulnerability findings, but not scanner errors.
# Do not pipe the scanner into jq: its exit status must be checked separately.
scanner=$1
shift
"$scanner" -format=json -scan=symbol "$@" > "$tmp/findings.json"

# The scanner emits module, package and symbol findings separately. A symbol
# finding has a function in the first trace frame (also in binary mode).
# Summarize each advisory/module at the strongest observed level.
jq -sr '
    if .[0].config.protocol_version != "v1.0.0" or
       .[0].config.scan_level != "symbol" then
        error("Expected a govulncheck symbol scan with JSON protocol v1.0.0")
    else . end
    | [ .[] | .finding? | select(. != null)
        | if (.osv | type) != "string" or
             (.trace[0].module | type) != "string" or
             ((.fixed_version // "") | type) != "string" then
            error("Invalid govulncheck finding")
          else . end ]
    | group_by([.osv, .trace[0].module, .trace[0].version, (.fixed_version // "")])
    | map({
        osv: .[0].osv,
        module: .[0].trace[0].module,
        version: .[0].trace[0].version,
        fixed: (.[0].fixed_version // ""),
        level: (if any(.[]; (.trace[0].function // "") != "") then "symbol"
                elif any(.[]; (.trace[0].package // "") != "") then "package"
                else "module" end)
      })
    | . as $findings
    | ($findings[] |
        "\(.osv) (\(.level)): \(.module)@\(.version // "unknown"), fix: \(if .fixed == "" then "not available" else .fixed end)"),
      (if any($findings[]; .level == "symbol" and .fixed != "") then
        "Applicable vulnerabilities with fixes are available.\n" | halt_error(1)
       else
        "No applicable vulnerabilities with fixes available."
       end)
' "$tmp/findings.json"
