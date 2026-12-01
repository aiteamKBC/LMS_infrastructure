"""Create a deterministic package outside Git: python build.py ABSOLUTE_OUTPUT.zip."""
import hashlib
import sys
import zipfile
from pathlib import Path


def main():
    root = Path(__file__).resolve().parent
    output = Path(sys.argv[1]).resolve()
    repository = next((p for p in root.parents if (p/'.git').exists()), None)
    if (not Path(sys.argv[1]).is_absolute() or output.suffix.lower() != '.zip' or
            repository is None or repository in output.parents):
        raise SystemExit('Select an absolute .zip path outside this Git repository.')
    output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_STORED) as archive:
        for name in ['clock.mjs', 'index.mjs']:
            info = zipfile.ZipInfo(name, date_time=(2026, 12, 2, 0, 0, 0))
            # Fixed OS metadata and no zlib stream make bytes reproducible on
            # both the Windows workstation and Linux CI, not just one host.
            info.create_system = 3
            info.compress_type = zipfile.ZIP_STORED
            info.external_attr = 0o644 << 16
            archive.writestr(info, (root/name).read_bytes().replace(b'\r\n',b'\n'))
    print(hashlib.sha256(output.read_bytes()).hexdigest())


if __name__ == '__main__':
    main()
