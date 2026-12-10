extends RefCounted
class_name BBBaseSession
## 현재 로그인 세션. 토큰을 보관하고, 옵션에 따라 ConfigFile(user://) 로 영속화한다.
## provider 는 자유 문자열("guest"/"google"/"apps-in-toss") — 재로그인 UI 분기에 유용.
## 값이 ""(빈 문자열)이면 "로그인 수단 불명" 을 뜻한다(미로그인 또는 세션 손상). 이때는
## 특정 provider 로 자동 로그인하지 말고 반드시 로그인 수단 선택 UI 를 띄워야 한다 —
## "guest" 로 기본값을 두면 실제 구글/앱인토스 유저가 게스트 계정으로 조용히 갈아타는 사고가 난다.
##
## 1.17.0+: 리프레시 토큰과 게스트 비밀값은 암호화 파일(user://bbbase_secrets.cfg, BBBaseSecretVault)에 둔다.
## 예전 평문 값은 세션을 만들 때(리프레시 토큰)와 게스트 비밀값을 처음 읽을 때 옮긴다. 평문은 암호화 파일에 쓴 값을
## 다시 읽어 확인한 뒤에만 지운다. OS.get_unique_id() 가 빈 플랫폼(Web 등)은 지금처럼 평문을 쓴다.

const CONFIG_PATH := "user://bbbase_session.cfg"
const SECTION := "session"
## 게스트 비밀값은 세션과 다른 파일에 둔다 — 로그아웃·세션 만료(clear)가 지우면 안 된다.
const GUEST_PATH := "user://bbbase_guest.cfg"
const GUEST_SECTION := "guest_secrets"
const SECURE_REFRESH_KEY := "refresh_token"
## "평문이 더 최신" 표시. 암호화 파일 쓰기가 실패해 평문에 쓴 값이 암호화 파일의 옛 값에 지지 않게 한다.
## 값과 같은 ConfigFile·같은 저장에서 쓰고 지운다(세션 파일은 SECTION 의 이 키, 게스트 파일은 이 섹션의 같은 키).
const REFRESH_PLAIN_NEWER := "refresh_token_plain_newer"
## 세션 파일의 device_id_source 값 — 기본 device_id(OS.get_unique_id())는 원값 대신 이 표식만 쓴다(1.17.0+).
const DEVICE_ID_SOURCE_OS := "os"
const GUEST_NEWER_SECTION := "guest_plain_newer"
## 평문 파일의 끝 표지(1.17.0+). _save_plain 이 맨 마지막 섹션에 쓰고, _load_plain 은 이 표지가 있는 .tmp 만 완전한 파일로 본다.
## 표지는 메모리의 ConfigFile 에는 남기지 않는다(읽을 때 지우고, 쓸 때 맨 끝에 다시 붙인다).
const PLAIN_END_SECTION := "bbbase_end"
const PLAIN_END_KEY := "complete"

## 검사 전용: null 이 아니면 OS.get_unique_id() 대신 이 문자열을 기본 device_id 로 본다("" 이면 지금 기기 ID 를 못 읽는 상황).
## 암호화 키(BBBaseSecretVault.unique_id_override)와는 따로 둔다.
static var os_unique_id_override: Variant = null

var user_id: String = ""
var access_token: String = ""
var refresh_token: String = ""
var provider: String = ""
## 게스트 로그인에 쓴 기기 ID(1.16.0+). 계정 삭제 때 이 기기의 게스트 비밀값을 지우는 데 쓴다.
## 게스트가 아닌 로그인·1.15.x 이하에서 저장된 세션은 "".
var device_id: String = ""

var _persist: bool
var _vault := BBBaseSecretVault.new()
var _migrated_guest_keys := {}
## 복원한 세션 파일에 표식(device_id_source="os")이 있었는데 그 실행에서 get_unique_id() 가 빈 값이었는지.
## true 면 이 세션을 다시 쓸 때 표식을 그대로 남긴다 — 빈 device_id 로 덮어쓰면 다음 실행에서 기기 ID 를 되살릴 수 없다.
## 새 로그인(set_session)·clear() 에서 내린다.
var _keep_os_device_marker := false


func _init(persist: bool) -> void:
	_persist = persist
	if _persist:
		_restore()


func is_logged_in() -> bool:
	return access_token != "" and user_id != ""


func set_session(p_provider: String, p_user_id: String, p_access: String, p_refresh: String,
		p_device_id: String = "") -> void:
	provider = p_provider
	user_id = p_user_id
	access_token = p_access
	refresh_token = p_refresh
	device_id = p_device_id
	_keep_os_device_marker = false
	if _persist:
		_save()


func update_tokens(p_access: String, p_refresh: String) -> void:
	access_token = p_access
	refresh_token = p_refresh
	if _persist:
		_save()


func clear() -> void:
	user_id = ""
	access_token = ""
	refresh_token = ""
	provider = ""
	device_id = ""
	_keep_os_device_marker = false
	if _persist:
		_vault.remove(SECURE_REFRESH_KEY)
		# .tmp 를 먼저 지운다 — 원본만 지우면 _load_plain 이 남은 .tmp 로 로그아웃한 세션을 되살린다.
		if FileAccess.file_exists(CONFIG_PATH + ".tmp"):
			DirAccess.remove_absolute(CONFIG_PATH + ".tmp")
		if FileAccess.file_exists(CONFIG_PATH):
			DirAccess.remove_absolute(CONFIG_PATH)


## 게스트 비밀값을 재시작 뒤에도 남길 수 있는지. false 면 서버에 발급을 요청하지 않는다 —
## 받은 값을 잃으면 비밀값 강제(ENFORCE) 프로젝트에서 그 게스트 계정에 다시 들어갈 수 없다.
## persist_session 과 무관하다: 기기 ID 는 남는데 비밀값만 사라지면 안 된다.
func can_store_guest_secret() -> bool:
	if not OS.is_userfs_persistent():
		return false
	var cfg := _load_plain(GUEST_PATH)
	return cfg != null and _save_plain(cfg, GUEST_PATH) == OK


## 이 프로젝트·기기 ID 에 저장해 둔 게스트 비밀값(없으면 ""). 암호화 파일 → 평문 순서로 읽고,
## 처음 읽을 때 평문에 있던 값을 암호화 파일로 옮긴다(이 프로젝트·기기 ID 의 항목만).
func load_guest_secret(project_id: String, device_id_: String) -> String:
	var key := _guest_key(project_id, device_id_)
	if not _migrated_guest_keys.has(key):
		_migrated_guest_keys[key] = true
		_migrate_guest(key)
	var cfg := _load_plain(GUEST_PATH)
	var plain: String = "" if cfg == null else cfg.get_value(GUEST_SECTION, key, "")
	if plain != "" and cfg.has_section_key(GUEST_NEWER_SECTION, key):
		return plain  # 평문이 더 최신
	var sec := _vault.read(_secure_guest_key(key))
	if sec.ok and sec.value != "":
		return sec.value
	return plain


func save_guest_secret(project_id: String, device_id_: String, secret: String) -> void:
	var key := _guest_key(project_id, device_id_)
	if _vault.available():
		_overwrite_marked_plain_guest(key, secret)
		if _vault.write(_secure_guest_key(key), secret, "write"):
			BBBaseSecretVault.fault("write:before-plain-delete")
			_erase_plain_guest(key)
			BBBaseSecretVault.fault("write:plain-deleted")
			return
		push_warning("[BBBase] 게스트 비밀값을 암호화 파일에 쓰지 못해 평문에 저장합니다")
	var cfg := _load_plain(GUEST_PATH)
	if cfg == null:
		push_warning("[BBBase] 게스트 비밀값 파일을 읽지 못해 저장하지 못했습니다: " + GUEST_PATH)
		return
	cfg.set_value(GUEST_SECTION, key, secret)
	if _vault.available():
		# 암호화 파일의 옛 값을 지우는 것도 실패할 수 있다 — 평문이 이기도록 같은 저장에 표시를 남긴다.
		cfg.set_value(GUEST_NEWER_SECTION, key, true)
	var err := _save_plain(cfg, GUEST_PATH)
	if err != OK:
		push_warning("[BBBase] 게스트 비밀값 저장 실패 (%d)" % err)
		return
	BBBaseSecretVault.fault("write:fallback-plain-saved")
	if _vault.available():
		_vault.remove(_secure_guest_key(key))


## 이 프로젝트·기기 ID 의 게스트 비밀값을 지운다(계정 삭제 뒤). 다른 기기 ID 의 값은 그대로 둔다.
func remove_guest_secret(project_id: String, device_id_: String) -> void:
	var key := _guest_key(project_id, device_id_)
	_vault.remove(_secure_guest_key(key))
	_erase_plain_guest(key)


## 평문에 있던 게스트 비밀값을 암호화 파일로 옮긴다(멱등). 암호화 파일을 읽지 못하면 아무것도 지우지 않는다.
func _migrate_guest(key: String) -> void:
	if not _vault.available():
		return
	var cfg := _load_plain(GUEST_PATH)
	if cfg == null:
		return
	var plain: String = cfg.get_value(GUEST_SECTION, key, "")
	if plain == "":
		return
	if cfg.has_section_key(GUEST_NEWER_SECTION, key):
		# 평문이 정본 — 암호화 파일의 값과 상관없이 덮어쓰고 확인한 뒤 평문과 표시를 함께 지운다.
		if not _vault.write(_secure_guest_key(key), plain, "migrate"):
			return
		BBBaseSecretVault.fault("migrate:before-plain-delete")
		_erase_plain_guest(key)
		BBBaseSecretVault.fault("migrate:plain-deleted")
		return
	var sec := _vault.read(_secure_guest_key(key))
	if not sec.ok:
		return
	if sec.value == "" and not _vault.write(_secure_guest_key(key), plain, "migrate"):
		return
	BBBaseSecretVault.fault("migrate:before-plain-delete")
	_erase_plain_guest(key)
	BBBaseSecretVault.fault("migrate:plain-deleted")


## "평문이 더 최신" 표시가 붙은 평문이 있으면 평문 값부터 새 값으로 바꿔 저장한다(표시는 그대로).
## 그 뒤 암호화 파일에 쓰고 평문·표시를 지우기 전에 멈춰도 표시 붙은 평문이 새 값이라 옛 값이 이기지 않는다.
func _overwrite_marked_plain_guest(key: String, secret: String) -> void:
	if secret == "":
		return
	var cfg := _load_plain(GUEST_PATH)
	if cfg == null or not cfg.has_section_key(GUEST_NEWER_SECTION, key):
		return
	cfg.set_value(GUEST_SECTION, key, secret)
	var err := _save_plain(cfg, GUEST_PATH)
	if err != OK:
		push_warning("[BBBase] 게스트 비밀값 평문 갱신 실패 (%d)" % err)
		return
	BBBaseSecretVault.fault("write:marked-plain-saved")


func _erase_plain_guest(key: String) -> void:
	var cfg := _load_plain(GUEST_PATH)
	if cfg == null:
		push_warning("[BBBase] 게스트 비밀값 파일을 읽지 못해 지우지 못했습니다: " + GUEST_PATH)
		return
	var has_value := cfg.has_section_key(GUEST_SECTION, key)
	var has_marker := cfg.has_section_key(GUEST_NEWER_SECTION, key)
	if not has_value and not has_marker:
		return
	# 값과 표시를 한 번의 저장으로 함께 지운다.
	if has_value:
		cfg.erase_section_key(GUEST_SECTION, key)
	if has_marker:
		cfg.erase_section_key(GUEST_NEWER_SECTION, key)
	var err := _save_plain(cfg, GUEST_PATH)
	if err != OK:
		push_warning("[BBBase] 게스트 비밀값 삭제 저장 실패 (%d)" % err)


## 파일이 없으면 빈 설정, 있는데 못 읽으면 null(덮어써서 다른 값까지 잃지 않게).
## 끝 표지가 있는 .tmp 는 rename 직전에 멈춘 완전한 최신 파일이라 원본보다 먼저 읽는다. 끝 표지가 없는 .tmp(덜 쓴 파일일 수 있다)는
## 원본이 없거나 깨졌을 때만 쓴다. 원본은 끝 표지가 없어도 읽는다(1.16 이하가 쓴 파일). 쓰기의 기준값도 이 함수에서 가져온다.
static func _load_plain(path: String) -> ConfigFile:
	var tmp := path + ".tmp"
	var t: ConfigFile = null
	if FileAccess.file_exists(tmp):
		t = ConfigFile.new()
		if t.load(tmp) != OK:
			t = null
		elif t.get_value(PLAIN_END_SECTION, PLAIN_END_KEY, false) == true:
			return _strip_end(t)
	var cfg := ConfigFile.new()
	if not FileAccess.file_exists(path):
		return cfg if t == null else _strip_end(t)
	if cfg.load(path) == OK:
		return _strip_end(cfg)
	return null if t == null else _strip_end(t)


static func _strip_end(cfg: ConfigFile) -> ConfigFile:
	if cfg.has_section(PLAIN_END_SECTION):
		cfg.erase_section(PLAIN_END_SECTION)
	return cfg


## .tmp 에 쓴 뒤 원본 자리로 옮긴다 — 쓰는 도중 멈춰도 원본(다른 기기 ID 의 값 포함)은 온전하다.
## 끝 표지를 맨 마지막 섹션에 붙여 쓴다(끝까지 쓴 파일만 표지가 있다). cfg 에는 표지를 남기지 않는다.
static func _save_plain(cfg: ConfigFile, path: String) -> Error:
	_strip_end(cfg)
	cfg.set_value(PLAIN_END_SECTION, PLAIN_END_KEY, true)
	var err := cfg.save(path + ".tmp")
	_strip_end(cfg)
	if err != OK:
		return err
	BBBaseSecretVault.fault("plain:before-rename")
	return OK if BBBaseSecretVault._replace(path + ".tmp", path) else ERR_FILE_CANT_WRITE


## 기기 ID 는 임의 문자열이라 해시해 ConfigFile 키로 쓴다.
func _guest_key(project_id: String, device_id_: String) -> String:
	return (project_id + ":" + device_id_).sha256_text()


func _secure_guest_key(key: String) -> String:
	return "guest." + key


func _save() -> void:
	# 리프레시 토큰을 먼저 암호화 파일에 쓴다 — 그 사이 멈추면 "옛 access + 새 refresh" 가 남아 refresh 로 회복된다.
	var plain_refresh := refresh_token
	var secure_ok := false
	var plain_newer := false
	if _vault.available():
		if refresh_token != "" and _refresh_marked_on_disk():
			# "평문이 더 최신" 표시가 남아 있다 — 평문 칸부터 새 값으로 바꿔 저장한다(표시는 그대로). 그래야 암호화 파일에 쓴 뒤
			# 평문 칸·표시를 비우기 전에 멈춰도 표시 붙은 옛 평문이 이기지 않는다.
			_write_session_file(refresh_token, true)
			BBBaseSecretVault.fault("write:marked-plain-saved")
		if refresh_token == "":
			_vault.remove(SECURE_REFRESH_KEY)
		elif _vault.write(SECURE_REFRESH_KEY, refresh_token, "write"):
			secure_ok = true
			plain_refresh = ""
			BBBaseSecretVault.fault("write:before-plain-delete")
		else:
			plain_newer = true  # 아래 best-effort 삭제가 실패해도 평문이 이기게
	_write_session_file(plain_refresh, plain_newer)
	if secure_ok:
		BBBaseSecretVault.fault("write:plain-deleted")
	if _vault.available() and refresh_token != "" and not secure_ok:
		# 확인 실패 — 평문(방금 쓴 세션 파일)이 정본. 암호화 파일의 항목은 best-effort 로 지운다.
		BBBaseSecretVault.fault("write:fallback-plain-saved")
		_vault.remove(SECURE_REFRESH_KEY)


func _refresh_marked_on_disk() -> bool:
	var cfg := _load_plain(CONFIG_PATH)
	return cfg != null and cfg.get_value(SECTION, REFRESH_PLAIN_NEWER, false) == true


func _write_session_file(plain_refresh: String, plain_newer := false) -> void:
	var cfg := ConfigFile.new()
	cfg.set_value(SECTION, "user_id", user_id)
	cfg.set_value(SECTION, "access_token", access_token)
	cfg.set_value(SECTION, "refresh_token", plain_refresh)
	if plain_newer:
		cfg.set_value(SECTION, REFRESH_PLAIN_NEWER, true)
	cfg.set_value(SECTION, "provider", provider)
	# 기본 device_id(= OS.get_unique_id())는 원값을 쓰지 않는다 — 암호화 파일의 키 재료라서, 같은 백업에 원값이 있으면
	# 백업만으로 암호화 파일을 열 수 있다. 표식만 남기고 읽을 때 되살린다. 사용자 지정 값은 지금처럼 원값.
	if (device_id != "" and device_id == _os_unique_id()) or (device_id == "" and _keep_os_device_marker):
		cfg.set_value(SECTION, "device_id", "")
		cfg.set_value(SECTION, "device_id_source", DEVICE_ID_SOURCE_OS)
	else:
		cfg.set_value(SECTION, "device_id", device_id)
	_save_plain(cfg, CONFIG_PATH)


static func _os_unique_id() -> String:
	return OS.get_unique_id() if os_unique_id_override == null else str(os_unique_id_override)


func _restore() -> void:
	var cfg := _load_plain(CONFIG_PATH)
	if cfg == null or not cfg.has_section(SECTION):
		return
	user_id = cfg.get_value(SECTION, "user_id", "")
	access_token = cfg.get_value(SECTION, "access_token", "")
	provider = cfg.get_value(SECTION, "provider", "")
	device_id = cfg.get_value(SECTION, "device_id", "")
	if cfg.get_value(SECTION, "device_id_source", "") == DEVICE_ID_SOURCE_OS:
		device_id = _os_unique_id()
		# 이 실행에서 기기 ID 를 못 읽었다(빈 값) — 세션을 다시 써도 표식은 남긴다. device_id 는 지금처럼 "".
		_keep_os_device_marker = device_id == ""
	var plain_refresh: String = cfg.get_value(SECTION, "refresh_token", "")
	refresh_token = plain_refresh
	if device_id != "" and device_id == _os_unique_id() and cfg.get_value(SECTION, "device_id", "") != "":
		# 1.16.0 이하 형식(원값) — 표식 형태로 한 번 다시 쓴다. 디스크의 refresh 칸·표시는 그대로 옮긴다.
		BBBaseSecretVault.fault("device-id:before-rewrite")
		_write_session_file(plain_refresh, cfg.get_value(SECTION, REFRESH_PLAIN_NEWER, false))
	# 세션(user_id)이 없으면 암호화 파일의 리프레시 토큰은 보지 않는다.
	if user_id == "" or not _vault.available():
		return
	if plain_refresh != "" and cfg.get_value(SECTION, REFRESH_PLAIN_NEWER, false):
		# 평문이 더 최신 — 평문을 쓰고, 암호화 파일에 덮어써 확인되면 평문 칸과 표시를 함께 비운다.
		if not _vault.write(SECURE_REFRESH_KEY, plain_refresh, "migrate"):
			return
		BBBaseSecretVault.fault("migrate:before-plain-delete")
		_write_session_file("")
		BBBaseSecretVault.fault("migrate:plain-deleted")
		return
	var sec := _vault.read(SECURE_REFRESH_KEY)
	if not sec.ok:
		return  # 읽기 실패 — 평문으로 폴백, 아무것도 지우지 않는다
	if sec.value != "":
		refresh_token = sec.value
	if plain_refresh == "":
		return
	# 마이그레이션: 암호화 파일에 값이 없으면 쓰고 확인한 뒤, 평문 칸만 비운다(멱등).
	if sec.value == "" and not _vault.write(SECURE_REFRESH_KEY, plain_refresh, "migrate"):
		return
	BBBaseSecretVault.fault("migrate:before-plain-delete")
	_write_session_file("")
	BBBaseSecretVault.fault("migrate:plain-deleted")
