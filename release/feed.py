"""Build and verify a signed Sparkle appcast. Does not publish files."""
import argparse
import base64
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
from urllib.parse import urlparse
from xml.etree import ElementTree as ET

NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", NS)
APP_ID = "local.yongza.HotspotSwitch"
APP_NAME = "KEEP MOVING AND CODE ON.app"


def app_identity(app):
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    details = subprocess.check_output(["codesign", "-d", "--verbose=4", app],
                                      stderr=subprocess.STDOUT, text=True)
    team = re.search(r"^TeamIdentifier=([A-Z0-9]{10})$", details, re.M)
    digest = re.search(r"^CDHash=([a-f0-9]{40})$", details, re.M)
    if not team or not digest or not re.search(r"^Authority=Developer ID Application:", details, re.M):
        raise ValueError("Expected a Developer ID Application signature")
    return team.group(1), digest.group(1)


def package_metadata(app, package):
    """Bind the feed to the exact signed app inside the installer."""
    identity = app_identity(app)
    installer = subprocess.check_output(["pkgutil", "--check-signature", package], text=True)
    signer = re.search(r"^\s*1\.\s+Developer ID Installer: .+ \(([A-Z0-9]{10})\)\s*$", installer, re.M)
    if not signer or signer.group(1) != identity[0]:
        raise ValueError("Installer and application must belong to the same Developer ID team")
    with tempfile.TemporaryDirectory(prefix="MovingFeed-") as work:
        root = Path(work) / "expanded"
        subprocess.run(["pkgutil", "--expand-full", package, root], check=True)
        component = root / "component.pkg"
        archive = component / "Scripts/Application.zip"
        if list(root.glob("*.pkg")) != [component] or list(root.rglob("Application.zip")) != [archive]:
            raise ValueError("Expected one bundled application package")
        extracted = Path(work) / "unpacked"
        subprocess.run(["ditto", "-x", "-k", archive, extracted], check=True)
        embedded = extracted / APP_NAME
        if embedded.is_symlink() or app_identity(embedded) != identity:
            raise ValueError("Installer contains a different signed application")
        info = plistlib.loads((embedded / "Contents/Info.plist").read_bytes())
        if info != plistlib.loads((app / "Contents/Info.plist").read_bytes()) or info.get("CFBundleIdentifier") != APP_ID:
            raise ValueError("Application identity or bundle metadata mismatch")
        metadata = ET.parse(component / "PackageInfo").getroot()
        distribution = ET.parse(root / "Distribution")
        options = distribution.find("options")
        if (metadata.get("identifier") != APP_ID + ".distribution" or
                metadata.get("version") != info["CFBundleVersion"] or
                options is None or options.get("hostArchitectures") != "arm64" or
                [v.get("min") for v in distribution.findall("./volume-check/allowed-os-versions/os-version")]
                != [info["LSMinimumSystemVersion"]]):
            raise ValueError("Installer build or system requirements do not match the application")
        return info


def xml(info, url, length, signature):
    root = ET.Element("rss", version="2.0")
    channel = ET.SubElement(root, "channel")
    title = info["CFBundleDisplayName"]
    ET.SubElement(channel, "title").text = title
    ET.SubElement(channel, f"{{{NS}}}bundleIdentifier").text = info["CFBundleIdentifier"]
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = title + " " + info["CFBundleShortVersionString"]
    for name, key in (("version", "CFBundleVersion"), ("shortVersionString", "CFBundleShortVersionString"),
                      ("minimumSystemVersion", "LSMinimumSystemVersion")):
        ET.SubElement(item, f"{{{NS}}}{name}").text = info[key]
    ET.SubElement(item, "enclosure", {"url": url, "length": str(length),
                    "type": "application/octet-stream", f"{{{NS}}}installationType": "package",
                    f"{{{NS}}}edSignature": signature})
    return ET.tostring(root, encoding="utf-8", xml_declaration=True)


def sign_feed(info, package, url, output, tool):
    """Use the same package and feed checks with Keychain and isolated test keys."""
    subprocess.run(["xcrun", "stapler", "validate", package], check=True)
    subprocess.run(["spctl", "--assess", "--type", "install", package], check=True)
    signature = subprocess.check_output(tool + ["-p", package], text=True).strip()
    if len(base64.b64decode(signature, validate=True)) != 64:
        raise ValueError("Unexpected signature length")
    subprocess.run(tool + ["--verify", package, signature], check=True)
    with tempfile.TemporaryDirectory(prefix="MovingAppcast-", dir=output.parent) as directory:
        draft = Path(directory) / output.name
        draft.write_bytes(xml(info, url, package.stat().st_size, signature))
        subprocess.run(tool + [draft], check=True)
        subprocess.run(tool + ["--verify", draft], check=True)
        with output.open("xb") as stream:
            stream.write(draft.read_bytes())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument("package", type=Path)
    parser.add_argument("url")
    parser.add_argument("output", type=Path)
    parser.add_argument("--tools", type=Path, required=True, help="Verified Sparkle bin directory")
    parser.add_argument("--account", required=True, help="Product-specific Sparkle keychain account")
    args = parser.parse_args()
    url = urlparse(args.url)
    if url.scheme != "https" or not url.hostname or url.username or not url.path.endswith(".pkg"):
        parser.error("Expected public HTTPS package URL")
    if args.output.suffix != ".xml" or args.output.exists():
        parser.error("Choose a new .xml file")
    try:
        info = package_metadata(args.app.resolve(), args.package.resolve())
    except (ValueError, OSError, subprocess.CalledProcessError, ET.ParseError, KeyError) as error:
        parser.error(str(error))
    if (not info.get("SUPublicEDKey") or info.get("SURequireSignedFeed") is not True or
            not info.get("SUFeedURL", "").startswith("https://")):
        parser.error("Expected an application with signed updates enabled")
    public = subprocess.check_output([args.tools / "generate_keys", "--account", args.account, "-p"], text=True)
    if public.strip() != info.get("SUPublicEDKey"):
        parser.error("Signing account and application do not match")
    tool = [args.tools / "sign_update", "--account", args.account]
    sign_feed(info, args.package, args.url, args.output, tool)


if __name__ == "__main__":
    main()
