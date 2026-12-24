"""Check interpreter and dependency isolation in the fork's macOS trial."""

import platform
import sys
from pathlib import Path

import feast
import pyarrow

version = sys.argv[1]
assert platform.machine() == "arm64"
assert f"{sys.version_info.major}.{sys.version_info.minor}" == version
assert Path(sys.prefix).resolve() == (Path.cwd() / ".venv").resolve()
assert Path(feast.__file__).resolve().is_relative_to(Path.cwd() / "sdk/python")
assert Path(pyarrow.__file__).resolve().is_relative_to(Path(sys.prefix).resolve())
print(version, sys.prefix, feast.__file__, pyarrow.__version__)
