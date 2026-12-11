"""Build a script-free, non-relocatable macOS installer from the signed app."""
import plistlib
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path


def run(*args):
    subprocess.run(args, check=True)


def fix_location(components):
    for component in components:
        component["BundleIsRelocatable"] = False
        component["BundleOverwriteAction"] = "upgrade"
        fix_location(component.get("ChildBundles", []))


app = Path(sys.argv[1]).resolve()
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
version = info["CFBundleShortVersionString"]
arch = subprocess.check_output(["lipo", "-archs", app / "Contents/MacOS/xst"], text=True).strip()
output = app.parent / f"xst-{version}-{arch}.pkg"
with tempfile.TemporaryDirectory(dir=app.parent, prefix=".pkg-") as temp:
    work = Path(temp)
    root = work / "root"
    run("ditto", app, root / "xst.app")
    manifest = work / "components.plist"
    run("pkgbuild", "--analyze", "--root", root, manifest)
    components = plistlib.loads(manifest.read_bytes())
    fix_location(components)
    manifest.write_bytes(plistlib.dumps(components))
    pkg = work / "install.pkg"
    run("pkgbuild", "--root", root, "--component-plist", manifest,
        "--identifier", "com.quwei.xst.installer", "--version", version,
        "--install-location", "/Applications", pkg)
    run("pkgutil", "--expand-full", pkg, work / "check")
    extracted = work / "check/Payload/xst.app"
    run("codesign", "--verify", "--deep", "--strict", extracted)
    resource = Path("Contents/Resources") / info["CFBundleIconFile"]
    if (extracted / resource).read_bytes() != (app / resource).read_bytes():
        raise ValueError("Packaged icon differs from the build")
    distribution = work / "distribution.xml"
    run("productbuild", "--synthesize", "--package", pkg, distribution)
    xml = ET.parse(distribution)
    xml.getroot().find("options").set("hostArchitectures", arch)
    volumes = ET.SubElement(xml.getroot(), "volume-check")
    versions = ET.SubElement(volumes, "allowed-os-versions")
    ET.SubElement(versions, "os-version", min=info["LSMinimumSystemVersion"])
    xml.write(distribution, encoding="utf-8", xml_declaration=True)
    product = work / "product.pkg"
    run("productbuild", "--distribution", distribution, "--package-path", work, product)
    product.replace(output)
print(output)
