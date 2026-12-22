"""ModelPackageStore — shared catalog, verified downloads, disk quota.

Mirrors ARCHITECTURE.md §4.2/§2.6 (ModelPackageStore) for Windows:
- Catalog is the shared file (shared/model-catalog.json).
- An artifact is installable only when status == "ready" and it carries a
  real sha256; anything else raises ModelMissing (never a fake success).
- Downloads are hash-verified; a mismatch deletes the file and raises
  ModelChecksumMismatch.
"""
from __future__ import annotations

import hashlib
import json
import os
import urllib.request

from .errors import ModelChecksumMismatch, ModelMissing

_CATALOG_PATH = os.path.join(
    os.path.dirname(__file__), "..", "..", "..", "shared", "model-catalog.json"
)
DEFAULT_QUOTA_BYTES = 4 * 1024 * 1024 * 1024


def load_catalog(path: str | None = None) -> dict:
    with open(os.path.normpath(path or _CATALOG_PATH), encoding="utf-8") as f:
        return json.load(f)


def sha256_of(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


class ModelStore:
    def __init__(self, root: str, catalog: dict | None = None,
                 platform: str = "windows", quota_bytes: int = DEFAULT_QUOTA_BYTES):
        self.root = root
        self.catalog = catalog or load_catalog()
        self.platform = platform
        self.quota_bytes = quota_bytes
        os.makedirs(root, exist_ok=True)

    def _package(self, package_id: str) -> dict:
        for pkg in self.catalog.get("packages", []):
            if pkg["packageID"] == package_id:
                return pkg
        raise ModelMissing(package_id)

    def artifact_for(self, package_id: str) -> dict:
        pkg = self._package(package_id)
        for art in pkg.get("artifacts", []):
            if art.get("platform") in (self.platform, "any"):
                return art
        raise ModelMissing(package_id)

    def package_dir(self, package_id: str) -> str:
        pkg = self._package(package_id)
        return os.path.join(self.root, f"{package_id}-{pkg['version']}")

    @staticmethod
    def _entries(art: dict) -> list[dict] | None:
        """Canonical file list for an artifact (single source for install and
        is_installed). None when the artifact is not downloadable yet."""
        if art.get("files"):
            return art["files"]
        if art.get("url") and art.get("sha256") not in (None, "PENDING-COMPUTE"):
            return [{
                "path": os.path.basename(art["url"].split("?")[0]),
                "url": art["url"],
                "sha256": art["sha256"],
            }]
        return None

    def is_installed(self, package_id: str) -> bool:
        try:
            art = self.artifact_for(package_id)
        except ModelMissing:
            return False
        if art.get("status") != "ready":
            return False
        entries = self._entries(art)
        if entries is None:
            return False
        base = self.package_dir(package_id)
        for entry in entries:
            p = os.path.join(base, entry["path"])
            if not os.path.exists(p):
                return False
            if entry.get("sha256") and sha256_of(p) != entry["sha256"]:
                return False
        return True

    def model_path(self, package_id: str) -> str:
        """Path to the primary model file of an installed single-file package."""
        if not self.is_installed(package_id):
            raise ModelMissing(package_id)
        art = self.artifact_for(package_id)
        if art.get("files"):
            return self.package_dir(package_id)
        for name in os.listdir(self.package_dir(package_id)):
            return os.path.join(self.package_dir(package_id), name)
        raise ModelMissing(package_id)

    def _download(self, url: str, dest: str) -> None:
        req = urllib.request.Request(url, headers={"User-Agent": "YingZao/0.1"})
        with urllib.request.urlopen(req) as resp, open(dest, "wb") as f:
            while True:
                chunk = resp.read(1024 * 1024)
                if not chunk:
                    break
                f.write(chunk)

    def install(self, package_id: str) -> str:
        art = self.artifact_for(package_id)
        if art.get("status") != "ready":
            raise ModelMissing(package_id)
        base = self.package_dir(package_id)
        os.makedirs(base, exist_ok=True)
        entries = self._entries(art)
        if entries is None:
            raise ModelMissing(package_id)
        for entry in entries:
            dest = os.path.join(base, entry["path"])
            if os.path.exists(dest) and sha256_of(dest) == entry["sha256"]:
                continue
            self._download(entry["url"], dest)
            if sha256_of(dest) != entry["sha256"]:
                os.remove(dest)
                raise ModelChecksumMismatch(
                    f"{package_id}/{entry['path']}: sha256 mismatch after download"
                )
        self._enforce_quota(protect=base)
        return base

    def _enforce_quota(self, protect: str | None = None) -> None:
        total = 0
        dirs = []
        for name in sorted(os.listdir(self.root)):
            p = os.path.join(self.root, name)
            if os.path.isdir(p):
                size = sum(
                    os.path.getsize(os.path.join(dp, f))
                    for dp, _, fs in os.walk(p) for f in fs
                )
                dirs.append((os.path.getmtime(p), p, size))
                total += size
        if total <= self.quota_bytes:
            return
        for _, p, size in sorted(dirs):  # oldest first
            if total <= self.quota_bytes:
                break
            if protect and os.path.abspath(p) == os.path.abspath(protect):
                continue
            import shutil

            shutil.rmtree(p, ignore_errors=True)
            total -= size
