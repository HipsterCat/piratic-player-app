# TEMP: Mac search walk. Never merge.

Launches the app and can take focus: only on a Mac nobody is using.

1. `git apply tools/mac-search-walk/walk.patch` (made on 6ed042fcd; for the older commits take
   `git checkout <commit> -- Piratic` first and re-apply by hand if a hunk fails).
2. `tools/mac-search-walk/build.sh fix` builds `/tmp/kp-searchtest/fix.app`.
3. `python3 tools/mac-search-walk/cases.py fix [case,case]`: 18 cases from Home, Search and a title page.
   `python3 tools/mac-search-walk/steps.py fix "none;back;back,place;place"`: is the next click into the field lost.
   `python3 tools/mac-search-walk/pop.py`: hover, pick, Back over a title page, with screenshots.

`drv.py` stops every copy when one becomes frontmost; in an active-window run remove its GUARD part.
The patch keeps the copy's windows transparent and inactive, without network (`Probe.quiet`, `prohibit`, `sandbox_init`):
for an active window drop those calls and send real events. Rows are fixtures.
Field position (130, 699) is for a 1280×774 window. `base/fix/fix2.txt`: results on main, fad0c720a, 6ed042fcd.
