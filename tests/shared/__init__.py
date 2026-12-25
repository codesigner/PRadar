"""Load the same sibling modules used by the packaged worker in source tests."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "shared" / "worker"))
