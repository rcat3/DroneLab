"""The app's copy of the settings tree (app/assets/hivesight/sender_defaults.json, for the Dart sender) is current."""
from __future__ import annotations

import export_defaults


def run(check):
    ok = export_defaults.OUT.exists() and export_defaults.OUT.read_text() == export_defaults.content()
    check("the app's sender_defaults.json matches DEFAULT_STATE and presets.json (run export_defaults.py)", ok, "")
