"""Check the lab's expected API capabilities without changing the core checkout."""
import re
import subprocess
import sys
from pathlib import Path
from xml.etree import ElementTree

lab = Path(__file__).resolve().parent
core = Path(sys.argv[1]) if len(sys.argv) > 1 else lab.parents[2] / "opnsense-core"
base = "src/opnsense/mvc/app/"
controllers = base + "controllers/OPNsense/"
firewall = controllers + "Firewall/Api/"


def source(path):
    return subprocess.check_output(
        ["git", "-C", core, "show", f"refs/tags/{version}:{path}"], text=True
    )


def check(label, actual, expected=True):
    if actual != expected:
        sys.exit(f"{version} {label} expected {expected}, got {actual}")


for line in (lab / "versions").read_text().splitlines():
    version, _, _ = line.split()
    timer = version in {"25.1", "25.7", "26.1.6"}
    modern = version in {"26.1.6", "26.7"}
    actions = source(firewall + "FilterBaseController.php")
    for action in ("savepoint", "cancelRollback", "revert"):
        check(action, f"function {action}Action(" in actions, timer)
    check("apply", "function applyAction(" in actions)
    dns = source(controllers + "Unbound/Api/SettingsController.php")
    check("DNS blocklists", "function searchDnsblAction(" in dns, modern)
    files = subprocess.check_output(
        ["git", "-C", core, "ls-tree", "--name-only", f"refs/tags/{version}:{firewall.rstrip('/')}"],
        text=True,
    ).splitlines()
    check("DNAT", "DNatController.php" in files, modern)
    if modern:
        controller = source(firewall + "DNatController.php")
        check("disabled flag", bool(re.search(r"function toggleRuleAction\(\$uuid, \$disabled", controller)))
        model = ElementTree.fromstring(source(base + "models/OPNsense/Firewall/DNat.xml"))
        for side in ("source", "destination"):
            endpoint = model.find(f".//rule/{side}")
            check(side + " network", endpoint.find("network") is not None)
            check(side + " address", endpoint.find("address").get("volatile"), "true")
    access = source(controllers + "Base/ApiControllerBase.php") + source(
        controllers + "Base/ApiMutableModelControllerBase.php"
    )
    check("read-only privilege", "user-config-readonly" in access)
    print(f"{version} matched the expected API capabilities")
