"""The ROM set, as the tools read it: a directory (MAME's unpacked set, the default
mame/roms/vr), a .zip or a .7z. open_set(path) gives an object with read(name) and namelist(),
as zipfile.ZipFile has them; names are matched without regard to case and directories inside
the set."""
import os
import subprocess
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# the files outside the repository (MAME with the ROM sets, references): openfpga-model1-local beside it, or M1_LOCAL
LOCAL = os.environ.get("M1_LOCAL") or os.path.join(os.path.dirname(ROOT), "openfpga-model1-local")
DEFAULT = os.path.join(LOCAL, "mame", "roms", "vr")


class _Dir:
    def __init__(self, path):
        self.files = {}
        for d, _, names in os.walk(path):
            for n in names:
                full = os.path.join(d, n)
                self.files.setdefault(n.lower(), full)
                self.files.setdefault(os.path.relpath(full, path).replace(os.sep, "/").lower(), full)

    def namelist(self):
        return sorted({os.path.basename(p) for p in self.files.values()})

    def read(self, name):
        with open(self.files[name.lower()], "rb") as f:
            return f.read()


class _Zip:
    def __init__(self, path):
        self.z = zipfile.ZipFile(path)
        self.names = {}
        for n in self.z.namelist():
            self.names.setdefault(n.lower(), n)
            self.names.setdefault(n.rsplit("/", 1)[-1].lower(), n)

    def namelist(self):
        return self.z.namelist()

    def read(self, name):
        return self.z.read(self.names[name.lower()])


class _SevenZip:
    """Windows' own tar reads the format."""
    def __init__(self, path):
        self.path = path
        self.tar = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), "System32", "tar.exe")
        out = subprocess.run([self.tar, "-tf", path], capture_output=True, text=True, check=True).stdout
        self.names = {}
        for n in (x.strip() for x in out.split("\n") if x.strip()):
            self.names.setdefault(n.lower(), n)
            self.names.setdefault(n.rsplit("/", 1)[-1].lower(), n)

    def namelist(self):
        return sorted(set(self.names.values()))

    def read(self, name):
        return subprocess.run([self.tar, "-xOf", self.path, self.names[name.lower()]],
                              capture_output=True, check=True).stdout


def open_set(path=None):
    path = path or DEFAULT
    if os.path.isdir(path):
        return _Dir(path)
    if path.lower().endswith(".7z"):
        return _SevenZip(path)
    return _Zip(path)
