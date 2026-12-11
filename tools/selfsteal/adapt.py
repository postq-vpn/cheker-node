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
    function("template_command", "    echo \"HTML templates are disabled.\"")
    replace("\ninstall_command() {\n    check_running_as_root", "\ninstall_command() {\n    check_running_as_root\n    if [[ -e /opt/caddy || -e /opt/nginx-selfsteal ]] ||\n        docker container inspect caddy-selfsteal >/dev/null 2>&1 ||\n        docker container inspect nginx-selfsteal >/dev/null 2>&1; then\n        log_error \"Existing installation detected; reinstall is disabled.\"\n        return 1\n    fi\n    docker info >/dev/null 2>&1 && docker compose version >/dev/null 2>&1 || {\n        log_error \"Install and start Docker Compose first.\"\n        return 1\n    }")
    replace("# Main execution\ncase \"$COMMAND\" in", "# Reshala standalone entry: Caddy only; no upstream network access.\nif [[ \"$WEB_SERVER\" != caddy || \"$COMMAND\" == template ]]; then\n    log_error \"Only Caddy without HTML templates is supported.\"\n    exit 1\nfi\nWEB_SERVER_EXPLICIT=true\ncase \"$COMMAND\" in\n    install|up|down|restart|uninstall|reissue-cert|reissue|recert|renew-ssl|edit|clean-logs|menu|\"\")\n        mkdir -p /run/lock\n        exec 9>/run/lock/reshala-selfsteal.lock\n        flock -n 9 || { log_error \"Another Selfsteal operation is running.\"; exit 1; }\n        ;;\nesac\n# Main execution\ncase \"$COMMAND\" in")
    replace("        # Caddy doesn't support proxy_protocol", "        # Caddy accepts PROXY protocol v1")
    replace("        echo -e \"${CYAN}     - xver: 0${NC}\"", "        echo -e \"${CYAN}     - xver: 1${NC}\"")
    replace("        xver_value=0", "        xver_value=1")
    replace("2. Xray Reality forwards traffic directly (xver: 0)", "2. Xray Reality forwards traffic via PROXY protocol (xver: 1)")
    replace("xver: 0${NC} - no proxy_protocol (Caddy requires xver: 0)", "xver: 1${NC} - PROXY protocol v1")
    replace("    echo -e \"${GRAY}   • Change template: $APP_NAME template${NC}\"\n", "    : # HTML templates disabled\n")
    replace("    echo -e \"${GRAY}   • Customize HTML content in: $HTML_DIR${NC}\"\n", "    : # HTML templates disabled\n")
    replace("        echo -e \"   ${WHITE}6)${NC} 🎨 Website templates\"\n", "        : # HTML templates disabled\n")
    replace("                    echo -e \"${BLUE}💡 Tip: Use option 6 to customize website templates${NC}\"\n", "                    : # HTML templates disabled\n")
    return code

if __name__ == "__main__":
    try:
        sys.stdout.write(build(pathlib.Path(sys.argv[1])))
    except (OSError, ValueError, KeyError) as exc:
        sys.exit(str(exc))
