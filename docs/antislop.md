## Code antislop check

Run `python3 tools/antislop.py .` (or pass a single file); add `--json` for
structured findings with severity. Python 3's standard library is sufficient.
The checker covers shell scripts and nginx/Compose configuration using conservative
static heuristics. Rules, severities, file globs and exclusions live together in
`tools/antislop-rules.json`; override with `--config FILE`. Exit status is 0 for
no errors (warnings may remain), 1 for secret-looking literals or stub bodies,
and 2 for invalid input/configuration. Diagnostics never quote source or secrets;
secret messages contain only the kind. Heuristics do not replace shell parsing,
security review or testing.

Put `# antislop: ignore[stub-body] - intentional extension hook` on the function
opening line to exempt an intentional stub. A marker on a finding's line or within
its multiline span can name comma-separated rule IDs; `# antislop: ignore - reason`
exempts all rules there. License comment blocks, generated/vendor directories and
the deliberately bad `tests/fixtures/` examples are excluded by default. Do not
suppress genuine findings merely to obtain a clean run. Run the offline checker
tests with `PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests -v`.
