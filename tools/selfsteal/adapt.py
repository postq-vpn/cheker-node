#!/usr/bin/env python3
"""Build local Caddy-only derivative; fail closed on upstream changes."""
import hashlib
import json
import pathlib
import re
import sys

def build(root):
    raw = (root / "upstream/selfsteal.sh").read_bytes()
    lock = json.loads((root / "upstream.lock").read_text())
    blob = hashlib.sha1(b"blob " + str(len(raw)).encode() + b"\0" + raw).hexdigest()
    if blob != lock["script_git_blob"]:
        raise ValueError("Upstream source does not match lock")
    code = raw.decode("utf-8")
    def replace(old, new):
        nonlocal code
        if code.count(old) != 1:
            raise ValueError("Upstream changed: " + old)
        code = code.replace(old, new, 1)
    def function(name, body):
        nonlocal code
        pattern = r"(?ms)^" + re.escape(name) + r"\(\) \{\n.*?^\}\n"
        code, count = re.subn(pattern, lambda _: name + "() {\n" + body + "\n}\n", code)
        if count != 1:
            raise ValueError("Upstream changed function: " + name)
    replace('DEFAULT_PORT="9443"', 'DEFAULT_PORT="1443"')
    replace('DOCKER_HUB_MIRRORS=("mirror.gcr.io" "dockerhub.timeweb.cloud" "huecker.io" "cr.yandex/mirror")', 'DOCKER_HUB_MIRRORS=("mirror.gcr.io")')
    function("download_template", '    create_dir_safe "$HTML_DIR"')
    for name in ("download_via_git", "download_via_api", "download_via_curl_fallback"):
        function(name, "    return 1")
    for name in ("check_for_updates", "update_script", "update_command"):
        function(name, '    echo "Selfsteal updates are delivered through Reshala."')
    function("check_for_updates_silent", "    return 0")
    function("install_management_script", '    log_info "Management is provided by Reshala; existing CLI is unchanged."')
    function("install_docker", '    log_error "Install Docker separately before Selfsteal."\n    return 1')
    replace('    rm -f "/usr/local/bin/$APP_NAME"', '    : # standalone CLI is not owned by Reshala')
    start = code.index("    # Install random template instead of default HTML")
    end = code.index("    # Install management script", start)
    code = code[:start] + '    create_dir_safe "$HTML_DIR" || return 1\n    local installed_template="None (empty directory)"\n\n' + code[end:]
    return code

if __name__ == "__main__":
    try:
        sys.stdout.write(build(pathlib.Path(sys.argv[1])))
    except (OSError, ValueError, KeyError) as exc:
        sys.exit(str(exc))
