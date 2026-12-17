"""Build the two generic iPhone shortcuts. Signing is separate from the Mac build."""
import argparse
from pathlib import Path
import plistlib
import subprocess
import tempfile
from uuid import uuid4


def workflow(automatic):
    # Omitting WFNetworks matches disconnection from any Wi-Fi network.
    data = {
        "WFWorkflowClientVersion": "5114.0.6.204",
        "WFWorkflowMinimumClientVersion": 900,
        "WFWorkflowMinimumClientVersionString": "900",
        "WFWorkflowIcon": {"WFWorkflowIconGlyphNumber": 59867, "WFWorkflowIconStartColor": 4274264319},
        "WFWorkflowTypes": [],
        "WFWorkflowImportQuestions": [],
        "WFWorkflowActions": [{
            "WFWorkflowActionIdentifier": "is.workflow.actions.personalhotspot.set",
            "WFWorkflowActionParameters": {"operation": "set", "OnValue": True},
        }],
    }
    if automatic:
        data["WFWorkflowTriggers"] = [{
            "WFTriggerIdentifier": "WFWifiTrigger",
            "WFTriggerSerializedParameters": {"WFConnectionType": "disconnected"},
            "WFTriggerUUID": str(uuid4()).upper(),
        }]
    return data


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--sign", action="store_true", help="Submit only the two templates to Apple for signing")
    args = parser.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    for automatic, name in [(True, "HotspotSwitch Wi-Fi"), (False, "HotspotSwitch On")]:
        path = args.output / (name + ".shortcut")
        payload = plistlib.dumps(workflow(automatic), sort_keys=False)
        if not args.sign:
            path.write_bytes(payload)
        else:
            with tempfile.TemporaryDirectory() as folder:
                source = Path(folder) / path.name
                source.write_bytes(payload)
                subprocess.run(["/usr/bin/shortcuts", "sign", "--mode", "anyone",
                                "--input", source, "--output", path], check=True)
        print(path)
