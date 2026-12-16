#!/usr/bin/env python3
"""Copy a Mach-O executable and its non-system libraries into a relocatable bundle."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys


def command(*args):
    return subprocess.check_output(args, text=True)


def rpaths(binary):
    lines = command("otool", "-l", str(binary)).splitlines()
    result = []
    for index, line in enumerate(lines):
        if line.strip() == "cmd LC_RPATH":
            for entry in lines[index + 1:index + 4]:
                if entry.strip().startswith("path "):
                    result.append(entry.strip().split(" ", 2)[1])
                    break
    return result


def main():
    if len(sys.argv) != 3:
        raise SystemExit("Naudojimas: bundle-macos-dependencies.py vykdomasis_failas katalogas")
    executable = Path(sys.argv[1]).resolve(strict=True)
    dest = Path(sys.argv[2])
    binary_dir, library_dir = dest / "bin", dest / "lib"
    binary_dir.mkdir(parents=True, exist_ok=True)
    library_dir.mkdir(parents=True, exist_ok=True)
    target = binary_dir / executable.name
    shutil.copy2(executable, target)
    os.chmod(target, 0o755)
    queue = [(executable, target)]
    copied = {}
    while queue:
        original, output = queue.pop(0)
        dependencies = command("otool", "-L", str(original)).splitlines()[1:]
        for line in dependencies:
            reference = line.strip().split(" (compatibility version", 1)[0]
            if reference.startswith(("/usr/lib/", "/System/Library/")):
                continue
            candidates = []
            if reference.startswith("@loader_path/"):
                candidates.append(original.parent / reference[len("@loader_path/"):])
            elif reference.startswith("@executable_path/"):
                candidates.append(executable.parent / reference[len("@executable_path/"):])
            elif reference.startswith("@rpath/"):
                suffix = reference[len("@rpath/"):]
                for path in rpaths(original) + rpaths(executable):
                    path = path.replace("@loader_path", str(original.parent))
                    path = path.replace("@executable_path", str(executable.parent))
                    candidates.append(Path(path) / suffix)
            else:
                candidates.append(Path(reference))
            found = next((path.resolve() for path in candidates if path.exists()), None)
            if found is None:
                raise RuntimeError(f"Nepavyko rasti bibliotekos {reference} ({original})")
            if found == original.resolve():
                continue
            library = library_dir / found.name
            if library.name in copied and copied[library.name] != found:
                first = hashlib.sha256(copied[library.name].read_bytes()).digest()
                second = hashlib.sha256(found.read_bytes()).digest()
                if first != second:
                    raise RuntimeError(f"Bibliotekų pavadinimai sutampa: {found} ir {copied[library.name]}")
            if library.name not in copied:
                copied[library.name] = found
                shutil.copy2(found, library)
                os.chmod(library, 0o755)
                subprocess.run(["install_name_tool", "-id", f"@loader_path/{library.name}", str(library)], check=True)
                queue.append((found, library))
            relative = f"@loader_path/../lib/{library.name}" if output == target else f"@loader_path/{library.name}"
            subprocess.run(["install_name_tool", "-change", reference, relative, str(output)], check=True)
    for library in library_dir.iterdir():
        subprocess.run(["codesign", "--force", "--sign", "-", str(library)], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", str(target)], check=True)


if __name__ == "__main__":
    main()
