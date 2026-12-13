# Linux fonts

The GTK app's system and monospaced fonts, loaded for the app's process only
(`PHBundledFonts` in `Playhouse/UI/Linux/GTKBundledFonts.swift`), so text has
SF Pro's widths and weights on every desktop. `scripts/linux/stage-desktop-assets.sh`
stages them as `Assets/Fonts` beside the executables.

`metrics.json` names the two families and holds the tracking the app adds to the
system font so Inter's advances match SF Pro's: regular weight's tracking in ems
by point size (linear between the sizes listed), plus the ems each heavier weight
adds. It was fitted to Core Text's widths of UI strings in SF Pro at 10 to 26 points
against Pango's widths in Inter; with it, Inter's widths are within 2% of SF Pro's
per string and match on average. The GTK tests that measure text with Pango read it too
(`LinuxUIFixture.appTextLayout`).

| File | Font | Source | License |
| --- | --- | --- | --- |
| `InterVariable.ttf`, `InterVariable-Italic.ttf` | Inter 4.1 | https://github.com/rsms/inter/releases/tag/v4.1 | SIL OFL 1.1 (`Inter-OFL.txt`) |
| `JetBrainsMono-Variable.ttf`, `JetBrainsMono-Variable-Italic.ttf` | JetBrains Mono 2.304 (`fonts/variable`) | https://github.com/JetBrains/JetBrainsMono/releases/tag/v2.304 | SIL OFL 1.1 (`JetBrainsMono-OFL.txt`) |
