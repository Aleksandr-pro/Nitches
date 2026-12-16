class_name WRS2ContentUpdater
extends Node

## Data-only updates; never mount or execute downloaded code or APKs.
## HTTPS authenticates GitHub, and the manifest's SHA-256 prevents partial or
## mismatched downloads. Files are bounded and checked before replacing data.
signal update_available(version: int)
signal update_applied(settings: Dictionary)
signal update_failed(message: String)

const MANIFEST_URL := "https://github.com/Aleksandr-pro/Nitches/releases/download/wrs2-content/WRS2-content-manifest.json"
const DATA_PREFIX := "https://github.com/Aleksandr-pro/Nitches/releases/download/wrs2-content/WRS2-content-v"
const MAX_BYTES := 65536
const DEFAULT_SETTINGS := {"schema": 1, "version": 0, "snow_particles": 2400, "forest_density_scale": 1.0}
var storage_path := "user://wrs2_content.json"
var settings: Dictionary = DEFAULT_SETTINGS.duplicate()
var _manifest: Dictionary = {}
var _request: HTTPRequest
var _phase := ""

func _ready() -> void:
	_request = HTTPRequest.new()
	_request.timeout = 15.0
	_request.max_redirects = 8
	_request.body_size_limit = MAX_BYTES
	add_child(_request)
	_request.request_completed.connect(_on_request_completed)
	load_installed()


static func parse_settings(bytes: PackedByteArray) -> Dictionary:
	if bytes.is_empty() or bytes.size() > MAX_BYTES:
		return {}
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not parsed is Dictionary:
		return {}
	var value: Dictionary = parsed
	for key: String in ["schema", "version", "snow_particles", "forest_density_scale"]:
		if not value.has(key) or not (value[key] is float or value[key] is int):
			return {}
	var schema := float(value["schema"])
	var version := float(value["version"])
	var snow := float(value["snow_particles"])
	var forest := float(value["forest_density_scale"])
	if schema != 1.0 or version < 1.0 or version > 1000000.0 or version != floor(version):
		return {}
	if snow < 0.0 or snow > 4000.0 or snow != floor(snow) or forest < 0.1 or forest > 1.0:
		return {}
	return {"schema": 1, "version": int(version), "snow_particles": int(snow), "forest_density_scale": forest}


static func parse_manifest(bytes: PackedByteArray) -> Dictionary:
	if bytes.is_empty() or bytes.size() > MAX_BYTES:
		return {}
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not parsed is Dictionary:
		return {}
	var value: Dictionary = parsed
	if not value.has("schema") or not value.has("version") or not value.has("sha256"):
		return {}
	if not (value["schema"] is float or value["schema"] is int) or not (value["version"] is float or value["version"] is int) or not value["sha256"] is String:
		return {}
	var version := float(value["version"])
	var digest: String = value["sha256"]
	if float(value["schema"]) != 1.0 or version < 1.0 or version > 1000000.0 or version != floor(version) or digest.length() != 64:
		return {}
	for ch in digest:
		if not "0123456789abcdef".contains(ch):
			return {}
	return {"schema": 1, "version": int(version), "sha256": digest}


func load_installed() -> void:
	settings = DEFAULT_SETTINGS.duplicate()
	if not FileAccess.file_exists(storage_path):
		return
	var file := FileAccess.open(storage_path, FileAccess.READ)
	if file == null or file.get_length() > MAX_BYTES:
		return
	var loaded := parse_settings(file.get_buffer(file.get_length()))
	if not loaded.is_empty():
		settings = loaded


## Validate and commit in one step. An invalid or interrupted update never
## replaces the installed content; a restart can still load the old file.
func install_bytes(bytes: PackedByteArray, manifest: Dictionary) -> bool:
	var candidate := parse_settings(bytes)
	if candidate.is_empty() or manifest.is_empty():
		return false
	if int(candidate["version"]) != int(manifest.get("version", -1)) or int(candidate["version"]) <= int(settings["version"]):
		return false
	var hash := HashingContext.new()
	if hash.start(HashingContext.HASH_SHA256) != OK:
		return false
	hash.update(bytes)
	if hash.finish().hex_encode() != str(manifest.get("sha256", "")):
		return false
	var temp := storage_path + ".tmp"
	var file := FileAccess.open(temp, FileAccess.WRITE)
	if file == null:
		return false
	file.store_buffer(bytes)
	file.flush()
	file.close()
	if DirAccess.rename_absolute(ProjectSettings.globalize_path(temp), ProjectSettings.globalize_path(storage_path)) != OK:
		return false
	settings = candidate
	return true


func check_for_update() -> void:
	if _phase != "":
		return
	_phase = "manifest"
	if _request.request(MANIFEST_URL, ["Cache-Control: no-cache"]) != OK:
		_phase = ""


func download_update() -> void:
	if _phase != "" or _manifest.is_empty():
		return
	_phase = "data"
	var url := DATA_PREFIX + str(int(_manifest["version"])) + ".json"
	if _request.request(url) != OK:
		_phase = ""
		update_failed.emit("Не удалось начать скачивание обновления.")


func _on_request_completed(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	var phase := _phase
	_phase = ""
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		if phase == "data":
			update_failed.emit("Не удалось скачать обновление. Проверьте интернет и попробуйте позже.")
		return
	if phase == "manifest":
		_manifest = parse_manifest(body)
		if not _manifest.is_empty() and int(_manifest["version"]) > int(settings["version"]):
			update_available.emit(int(_manifest["version"]))
	elif phase == "data":
		if install_bytes(body, _manifest):
			update_applied.emit(settings)
		else:
			update_failed.emit("Обновление повреждено или несовместимо. Старые данные сохранены.")
