#!/usr/bin/env python3
"""Static checks for the installer association template.

The isolated test build must use the same value names and command layout as
production while writing under a throwaway HKCU root. These checks fail when a
future edit lets the two branches drift or reintroduces an unconditional key
deletion.
"""

from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
ISS = ROOT / "windows" / "installer" / "reader.iss"
CPP = ROOT / "windows" / "runner" / "pdf_association.cpp"
DART = ROOT / "lib" / "platform" / "windows_pdf_association.dart"

CHECKS = 0


def require(condition: bool, message: str) -> None:
    global CHECKS
    CHECKS += 1
    if not condition:
        raise SystemExit(f"FAIL: {message}")


def read(path: pathlib.Path) -> str:
    return path.read_text(encoding="utf-8")


def main() -> None:
    iss = read(ISS)
    cpp = read(CPP)
    dart = read(DART)

    macros = re.search(
        r"#ifdef IsolatedTest\s+(.*?)#else\s+(.*?)#endif", iss, re.S
    )
    require(macros is not None, "the IsolatedTest macro branch is missing")
    isolated, production = macros.group(1), macros.group(2)

    for value in (
        r'Software\Classes',
        r'Software\LumaLeaf\Reader\Capabilities',
        r'Software\RegisteredApplications',
    ):
        require(value in production, f"production root is missing {value}")
        require(value not in isolated, f"isolated branch leaks production root {value}")
    for value in (
        r'Software\LumaLeaf\ReaderIsolatedTest\Classes',
        r'Software\LumaLeaf\ReaderIsolatedTest\Capabilities',
        r'Software\LumaLeaf\ReaderIsolatedTest\RegisteredApplications',
    ):
        require(value in isolated, f"isolated root is missing {value}")

    require(
        re.search(r"\b(?:uninsdeletekey|uninsdeletevalue|deletekey)\b", iss, re.I)
        is None,
        "unconditional registry deletion flag is not allowed",
    )

    registry = re.search(r"\[Registry\]\s*(.*?)(?:\n\[|\Z)", iss, re.S)
    require(registry is not None, "the [Registry] section is missing")
    lines = [
        line.strip()
        for line in registry.group(1).splitlines()
        if line.strip()
        and not line.strip().startswith(";")
        and not line.strip().startswith("#")
    ]
    require(len(lines) >= 8, "expected the full association registration")
    for line in lines:
        require(
            "Tasks: openwith" in line,
            f"association entry is not gated by the openwith task: {line}",
        )
        require(
            "UserChoice" not in line and "FileExts" not in line,
            f"the installer must not write protected choice values: {line}",
        )
        if (
            ".pdf" in line
            and "OpenWithProgids" not in line
            and "FileAssociations" not in line
        ):
            require(
                False,
                f"the installer may only offer .pdf through OpenWithProgids: {line}",
            )

    for expected in (
        r"{#ClassesRoot}\LumaLeaf.Reader.PDF\shell\open\command",
        'ValueData: """{app}\\{#ReaderExe}"" ""%1"""',
        'Subkey: "{#RegisteredApplicationsRoot}"; ValueType: string; ValueName: "LumaLeaf Reader"',
        'Subkey: "{#CapabilitiesRoot}\\FileAssociations"; ValueType: string; ValueName: ".pdf"',
        "ChangesAssociations=yes",
        "PrivilegesRequired=lowest",
        "AppId={{7B33190C-480A-400E-A4E4-6196CACCE4A8}",
    ):
        require(expected in iss, f"missing installer contract: {expected}")

    files = re.search(r"\[Files\]\s*(.*?)(?:\n\[|\Z)", iss, re.S)
    require(files is not None, "the [Files] section is missing")
    payload = [
        line.strip()
        for line in files.group(1).splitlines()
        if line.strip()
        and not line.strip().startswith(";")
        and not line.strip().startswith("#")
    ]
    require(
        any(
            r'Source: "{#ReleaseDir}\data\*"; DestDir: "{app}\data";'
            r" Flags: ignoreversion recursesubdirs createallsubdirs" in line
            for line in payload
        ),
        "the whole data directory must be installed recursively so "
        "data/licenses/quirewise/NOTICES.txt and the other license files are kept",
    )
    require(
        not any("Excludes:" in line and "\\data\\" in line for line in payload),
        "the installer must not exclude files from the data license tree",
    )
    build = read(ROOT / "windows" / "installer" / "build.ps1")
    package = read(ROOT / "tools" / "package_release.ps1")
    require(
        "data/licenses/quirewise/NOTICES.txt" in build
        and "third_party/quirewise/NOTICES.txt" in build,
        "the installer build must compare the staged NOTICES.txt with the verified upstream file",
    )
    require(
        "data/licenses/quirewise/NOTICES.txt" in package
        and "data/licenses/MIT.txt" in package,
        "release packaging must require the Quirewise NOTICES.txt and the existing license files",
    )

    # A negative shell icon index selects the embedded resource by ID.
    runner = ROOT / "windows" / "runner"
    require(
        re.search(r"#define\s+IDI_PDF_DOCUMENT\s+102\b", read(runner / "resource.h"))
        and re.search(r'IDI_PDF_DOCUMENT\s+ICON\s+"resources\\\\pdf_document\.ico"',
                      read(runner / "Runner.rc"))
        and any(
            r"\LumaLeaf.Reader.PDF\DefaultIcon" in line
            and r'ValueData: """{app}\{#ReaderExe}"",-102"' in line
            for line in lines
        ),
        "the PDF file association must select the embedded document icon",
    )

    run = re.search(r"\[Run\]\s*(.*?)(?:\n\[|\Z)", iss, re.S)
    require(run is not None, "the [Run] section is missing")
    require(
        "ms-settings:defaultapps" in run.group(1)
        and "postinstall" in run.group(1)
        and "unchecked" in run.group(1)
        and "skipifsilent" in run.group(1)
        and "Check: OfferDefaultApps" in run.group(1),
        "the finish-page settings link must stay opt-in and silent-safe",
    )

    for expected in (
        "RegDeleteKeyIncludingSubkeys",
        "OwnsAssociation",
        "RemoveOwnedAssociation",
        "CurUninstallStepChanged",
        "InitializeUninstall",
    ):
        require(expected in iss, f"missing ownership-aware cleanup: {expected}")

    require(
        'kChannelName[] = "lumaleaf/windows_pdf_association"' in cpp,
        "native channel name changed",
    )
    require(
        "channelName = 'lumaleaf/windows_pdf_association'" in dart,
        "Dart channel name changed",
    )
    require(
        'kProgId[] = L"LumaLeaf.Reader.PDF"' in cpp
        and "LumaLeaf.Reader.PDF" in iss,
        "the stable ProgID is not shared by native and installer code",
    )
    require(
        'kRegisteredName[] = L"LumaLeaf Reader"' in cpp
        and "LumaLeaf Reader" in iss,
        "the registered application name is not shared",
    )
    require(
        "QueryCurrentDefault" in cpp and "ms-settings:defaultapps" in cpp,
        "native query or settings jump is missing",
    )

    print(f"Template checks passed ({CHECKS}).")


if __name__ == "__main__":
    try:
        main()
    except SystemExit as error:
        print(error, file=sys.stderr)
        raise
