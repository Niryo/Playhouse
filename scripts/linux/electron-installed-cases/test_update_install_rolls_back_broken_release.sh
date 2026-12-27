# case-contract: test_update_install_rolls_back_broken_release | A release whose bridge daemon doesn't run passes download verification but fails the installer's health check after the swap, so the installer puts the previous version back: the installed app, command-line tool and daemon are the old version again, nothing is left staged, and the app is told that the update didn't install and why until that is dismissed, while the release stays offered. A release whose command-line tool doesn't run can't start its own installer, so the install is reported as failed until dismissed and the installed app is untouched.
#
# The Electron package's counterpart of installed-cases/: the signed 0.1.12 package installs an
# Electron app that cannot start, so the installer's launch check fails after APT replaced the files
# and it reinstalls the signed 0.1.10 package. A package whose own installation step can't run is
# the signed 0.1.13 package, whose preinst script fails, so APT never replaces anything. The
# fixture's 0.1.10 opens the debugging port too (build-update-fixtures-in-container.sh), so the
# window the installer reopens is driven like the first.
source "$(dirname "${BASH_SOURCE[0]}")/support.sh"

printf 'Rollback 1/3: a signed release that cannot start is rolled back\n'
select_offer 0.1.12
ui_activate update-check-now
poll 20 ui_text_is update-action 'Update to 0.1.12'
before_app="$first_app"
ui_activate update-action
poll 100 has_record rolledBack
installed_versions_are 0.1.10
adopt_reopened_desktop "$before_app" 60
# The installer writes its record after relaunch. The desktop's next update.launched
# consumes that record, discards the spent archives and publishes the notice.
poll 15 ui_text_is update-notice "Update didn't install"
nothing_staged 0.1.12
message="$(record_field message)"
[[ -n "$message" && "$message" != None ]]
ui_help_contains update-notice "$message"
capture_state rolled-back update-notice
assert_status 's["currentVersion"]=="0.1.10" and s["lastInstall"]["status"]=="rolledBack" and s["available"]["version"]=="0.1.12"'
[[ "$(launched_install_field status)" == rolledBack ]]

printf 'Rollback 2/3: dismissing the notice shows the release still offered\n'
ui_activate update-notice
ui_absent update-notice
[[ "$(launched_install_field status)" == None ]]
poll 15 ui_text_is update-action 'Update to 0.1.12'
expect_phase available
capture_state still-offered update-action

printf 'Rollback 3/3: a package whose installation step fails leaves the installed version untouched\n'
baseline_hash="$(installed_hash)"
select_offer 0.1.13
ui_activate update-check-now
poll 20 ui_text_is update-action 'Update to 0.1.13'
before_app="$first_app"
ui_activate update-action
poll 100 has_record failed
installed_versions_are 0.1.10
[[ "$(installed_hash)" == "$baseline_hash" ]]
adopt_reopened_desktop "$before_app" 60
poll 15 ui_text_is update-notice "Update didn't install"
message="$(record_field message)"
grep -q '0.1.10 is still installed' <<<"$message"
ui_help_contains update-notice '0.1.10 is still installed'
capture_state install-step-failed update-notice
[[ "$(launched_install_field status)" == failed ]]
ui_activate update-notice
ui_absent update-notice
[[ "$(launched_install_field status)" == None ]]
printf 'Electron Linux installed 1/1: test_update_install_rolls_back_broken_release passed.\n'
