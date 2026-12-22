"""ProjectStore — the only reader/writer of ProjectFile JSON (schema v1).

Contract (shared/project-schema.json, ARCHITECTURE.md §5):
- One format for projects and templates (`kind` distinguishes).
- Unknown fields are preserved on load/save round-trip (we keep the raw dict).
- schemaVersion migrations are centralized here (`migrate`).
"""
from __future__ import annotations

import copy
import json
import os
import uuid
from datetime import datetime, timezone, timedelta

from .errors import SchemaValidationError

_SCHEMA_PATH = os.path.join(
    os.path.dirname(__file__), "..", "..", "..", "shared", "project-schema.json"
)
_TEMPLATES_DIR = os.path.join(
    os.path.dirname(__file__), "..", "..", "..", "shared", "templates"
)

TZ_TAIPEI = timezone(timedelta(hours=8))


def _load_schema() -> dict:
    with open(os.path.normpath(_SCHEMA_PATH), encoding="utf-8") as f:
        return json.load(f)


_SCHEMA = None


def validate(project: dict) -> None:
    """Validate against shared/project-schema.json. Raises SchemaValidationError."""
    global _SCHEMA
    if _SCHEMA is None:
        _SCHEMA = _load_schema()
    import jsonschema

    validator = jsonschema.Draft202012Validator(_SCHEMA)
    errors = sorted(validator.iter_errors(project), key=lambda e: list(e.path))
    if errors:
        raise SchemaValidationError(
            [f"{'/'.join(str(p) for p in e.path) or '<root>'}: {e.message}" for e in errors]
        )
    # Cross-field rules not expressible in the schema:
    if project.get("kind") == "template":
        if not project.get("templateMeta"):
            raise SchemaValidationError(["templateMeta: template kind requires templateMeta"])
        for clip in project.get("clips", []):
            if "slot" not in (clip.get("source") or {}):
                raise SchemaValidationError(
                    [f"clips/{clip.get('clipID')}: template clips must reference a slot"]
                )
    ids = [a["assetID"] for a in project.get("assets", [])]
    if len(ids) != len(set(ids)):
        raise SchemaValidationError(["assets: duplicate assetID"])
    for clip in project.get("clips", []):
        src = clip.get("source") or {}
        if "assetID" in src and src["assetID"] not in ids:
            raise SchemaValidationError(
                [f"clips/{clip.get('clipID')}: unknown assetID {src['assetID']}"]
            )


def migrate(project: dict) -> dict:
    """Central migration entry. v1 is the first version; future versions chain here."""
    version = project.get("schemaVersion")
    if version == 1:
        return project
    raise SchemaValidationError([f"schemaVersion: unsupported version {version!r}"])


def now_iso() -> str:
    return datetime.now(TZ_TAIPEI).isoformat(timespec="seconds")


def new_project(title: str, aspect: str = "9:16") -> dict:
    sizes = {"9:16": (1080, 1920), "16:9": (1920, 1080), "1:1": (1080, 1080)}
    w, h = sizes.get(aspect, (1080, 1920))
    ts = now_iso()
    project = {
        "schemaVersion": 1,
        "kind": "project",
        "id": str(uuid.uuid4()).upper(),
        "title": title,
        "createdAt": ts,
        "updatedAt": ts,
        "canvas": {"aspect": aspect, "width": w, "height": h, "fps": 30},
        "assets": [],
        "clips": [],
        "audioTracks": [],
        "subtitles": {"source": "none", "burnIn": False, "cues": []},
        "photoSteps": [],
        "templateMeta": None,
        "beats": None,
        "exportHistory": [],
    }
    validate(project)
    return project


def load_project(path: str) -> dict:
    with open(path, encoding="utf-8") as f:
        project = json.load(f)
    project = migrate(project)
    validate(project)
    return project


def save_project(project: dict, path: str) -> None:
    project = copy.deepcopy(project)
    project["updatedAt"] = now_iso()
    validate(project)
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(project, f, ensure_ascii=False, indent=2)
    os.replace(tmp, path)


def load_template(template_id: str) -> dict:
    path = os.path.join(os.path.normpath(_TEMPLATES_DIR), f"{template_id}.cliptemplate.json")
    template = load_project(path)
    if template.get("kind") != "template":
        raise SchemaValidationError([f"{template_id}: not a template"])
    return template


def list_builtin_templates() -> list[dict]:
    out = []
    tdir = os.path.normpath(_TEMPLATES_DIR)
    if os.path.isdir(tdir):
        for name in sorted(os.listdir(tdir)):
            if name.endswith(".cliptemplate.json"):
                t = load_project(os.path.join(tdir, name))
                out.append(
                    {
                        "templateID": t["templateMeta"]["id"],
                        "title": t["templateMeta"]["title"],
                        "aspect": t["templateMeta"]["aspect"],
                        "slots": t.get("slots", []),
                    }
                )
    return out


def project_duration(project: dict) -> float:
    ends = [
        float(c.get("timelineStart", 0)) + float(c.get("duration", 0))
        for c in project.get("clips", [])
    ]
    return max(ends) if ends else 0.0
