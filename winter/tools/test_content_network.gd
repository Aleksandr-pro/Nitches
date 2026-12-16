extends SceneTree

const UPDATER := preload("res://scripts/content_updater.gd")
var updater: WRS2ContentUpdater
var done := false

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var path := "user://wrs2_network_smoke.json"
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	updater = UPDATER.new()
	updater.storage_path = path
	root.add_child(updater)
	updater.update_available.connect(func(version: int) -> void:
		print("[wrs2-update] offered version ", version)
		updater.download_update())
	updater.update_applied.connect(func(settings: Dictionary) -> void:
		print("[wrs2-update] PASS downloaded and installed version ", settings["version"])
		done = true
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
		quit(0))
	updater.update_failed.connect(func(message: String) -> void:
		print("[wrs2-update] FAIL ", message)
		done = true
		quit(1))
	updater.check_for_update()
	await create_timer(45.0).timeout
	if not done:
		print("[wrs2-update] FAIL timed out checking or downloading")
		quit(1)
