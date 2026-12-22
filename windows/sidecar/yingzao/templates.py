"""Template application — deterministic algorithm shared by both platforms.

Spec: ARCHITECTURE.md §3.3 + §5. A template is a ProjectFile with kind=template;
applying it fills slots with user assets and yields a normal project.

Rules (v1, must match the Swift implementation exactly; golden files in
shared/golden/ pin the behavior):
1. Output kind="project"; id/title/createdAt/updatedAt come from the apply input
   (updatedAt = createdAt); canvas comes from the template.
2. Assets are copied from the apply input.
3. For each template clip, in order:
   - asset = slotAssignments[clip.source.slot]
   - duration d: template clip duration if present; else the asset duration for
     video; else 3.0 (default photo duration).
   - video asset: d = min(d, asset.duration); sourceRange = {start: 0, duration: d}.
   - photo asset: no sourceRange; if the clip has no kenburns effect, append the
     default {type: kenburns, fromScale: 1.0, toScale: 1.1, anchor: center}.
   - timelineStart is recomputed cumulatively (0, then sum of prior durations).
   - speed / volume / effects are copied from the template clip.
4. Music: if templateMeta.music exists and the input provides musicAssetID,
   emit one bgm audioTrack {volume 0.35, fadeOut 1.0, duckUnderVoice true}.
5. subtitles are copied from the template; photoSteps=[]; exportHistory=[];
   templateMeta=null; beats copied from the template.
"""
from __future__ import annotations

import copy

from .errors import SchemaValidationError
from .project_store import validate

DEFAULT_PHOTO_DURATION = 3.0
DEFAULT_KENBURNS = {"type": "kenburns", "fromScale": 1.0, "toScale": 1.1, "anchor": "center"}


def _round6(x: float) -> float:
    # Keep golden outputs stable across platforms (avoid 1.17+1.18 float noise).
    return round(float(x) + 0.0, 6)


def apply_template(template: dict, apply_input: dict) -> dict:
    if template.get("kind") != "template":
        raise SchemaValidationError(["apply: source is not a template"])
    assets = {a["assetID"]: a for a in apply_input.get("assets", [])}
    assignments = apply_input.get("slotAssignments", {})

    clips = []
    cursor = 0.0
    for tclip in template.get("clips", []):
        slot = (tclip.get("source") or {}).get("slot")
        if slot not in assignments:
            raise SchemaValidationError([f"apply: slot {slot} has no assigned asset"])
        asset = assets[assignments[slot]]
        atype = asset["type"]

        if tclip.get("duration") is not None:
            duration = float(tclip["duration"])
        elif atype == "video":
            duration = float(asset["duration"])
        else:
            duration = DEFAULT_PHOTO_DURATION

        effects = copy.deepcopy(tclip.get("effects", []))
        clip = {
            "clipID": tclip["clipID"],
            "source": {"assetID": asset["assetID"]},
            "timelineStart": _round6(cursor),
            "speed": tclip.get("speed", 1.0),
            "volume": tclip.get("volume", 1.0),
            "effects": effects,
        }
        if atype == "video":
            duration = min(duration, float(asset["duration"]))
            clip["sourceRange"] = {"start": 0.0, "duration": _round6(duration)}
        elif atype == "photo":
            if not any(e.get("type") == "kenburns" for e in effects):
                effects.append(copy.deepcopy(DEFAULT_KENBURNS))
        clip["duration"] = _round6(duration)
        # Keep key order stable for golden comparison: sourceRange before timelineStart.
        ordered = {"clipID": clip["clipID"], "source": clip["source"]}
        if "sourceRange" in clip:
            ordered["sourceRange"] = clip["sourceRange"]
        for key in ("timelineStart", "duration", "speed", "volume", "effects"):
            ordered[key] = clip[key]
        clips.append(ordered)
        cursor += duration

    audio_tracks = []
    music_asset = apply_input.get("musicAssetID")
    if (template.get("templateMeta") or {}).get("music") and music_asset:
        audio_tracks.append(
            {
                "trackID": "bgm",
                "source": {"assetID": music_asset},
                "timelineStart": 0.0,
                "volume": 0.35,
                "fadeOut": 1.0,
                "duckUnderVoice": True,
            }
        )

    project = {
        "schemaVersion": 1,
        "kind": "project",
        "id": apply_input["projectID"],
        "title": apply_input["title"],
        "createdAt": apply_input["createdAt"],
        "updatedAt": apply_input["createdAt"],
        "canvas": copy.deepcopy(template["canvas"]),
        "assets": copy.deepcopy(apply_input.get("assets", [])),
        "clips": clips,
        "audioTracks": audio_tracks,
        "subtitles": copy.deepcopy(
            template.get("subtitles")
            or {"source": "none", "burnIn": False, "cues": []}
        ),
        "photoSteps": [],
        "templateMeta": None,
        "beats": copy.deepcopy(template.get("beats")),
        "exportHistory": [],
    }
    validate(project)
    return project
