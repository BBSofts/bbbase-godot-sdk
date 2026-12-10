extends RefCounted
class_name BBBaseSecretVault
## 리프레시 토큰·게스트 비밀값을 담는 암호화 파일(1.17.0+). BBBaseSession 이 쓴다.
##
## Godot 만으로는 OS 보안 저장소(Keychain·Keystore)를 쓸 수 없어서(GDExtension·네이티브 플러그인 필요),
## user://bbbase_secrets.cfg 를 ConfigFile.save_encrypted_pass 로 암호화한다. 키는
## sha256(OS.get_unique_id() + ":bbbase.secret.v1") — 파일만 복사해 다른 기기로 옮기면 열리지 않는다.
## 같은 기기에서 앱 권한을 가진 쪽(루팅·탈옥 포함)은 키를 다시 만들 수 있으므로 그것은 막지 못한다.
## OS.get_unique_id() 가 빈 플랫폼(Web 등)에서는 available() 이 false 이고 호출자가 지금처럼 평문을 쓴다.
##
## 파일은 통째로 다시 쓰므로 .tmp 에 쓰고 → 다시 읽어 확인하고 → 원본 자리로 rename 한다.
## 읽을 때 .tmp 가 정상으로 열리면(rename 직전에 멈춘 경우) 그것이 가장 최근 상태라 .tmp 를 쓴다.
## 기존 파일을 열 수 없으면(다른 기기의 백업 복원·get_unique_id() 변경) 쓰기 때 그 파일을 지우지 않고 PATH + ".unreadable"
## (이미 있으면 ".unreadable.1", ".unreadable.2" …)로 옮겨 보존한 뒤 새 파일을 시작한다. 옮긴 파일은 SDK 가 다시 읽지 않는다.
## 옮기는 것은 내용이 이 키로 열리지 않는 오류(MOVABLE_LOAD_ERRORS)뿐이다 — 일시적일 수 있는 열기 오류면 아무 파일도 건드리지 않는다.
## 비밀값과 토큰은 로그에 남기지 않는다(키 이름만).

const PATH := "user://bbbase_secrets.cfg"
const TMP_PATH := "user://bbbase_secrets.cfg.tmp"
const UNREADABLE_SUFFIX := ".unreadable"
const SECTION := "secrets"
const KEY_SALT := ":bbbase.secret.v1"

## 검사 전용: 단계 경계마다 단계 이름으로 불린다(검사는 여기서 프로세스를 kill 한다).
static var fault_hook: Callable
## 검사 전용: null 이 아니면 OS.get_unique_id() 대신 이 문자열로 키를 만든다("" 이면 보안 저장소 없음).
static var unique_id_override: Variant = null
## 검사 전용: null 이 아니면 _load 가 원본(load_error_override)·.tmp(tmp_load_error_override)를 실제로 열지 않고 이 오류 코드로 본다.
## 파일이 있을 때만 적용된다. 기본값 null 이면 동작이 바뀌지 않는다.
static var load_error_override: Variant = null
static var tmp_load_error_override: Variant = null

## 파일 내용이 이 키로 열리지 않는다는 뜻의 오류 — 다른 기기의 키(MD5 불일치 16)·손상·형식 아님(15)·복호화 뒤 파싱 실패.
## 이 오류만 .unreadable 로 옮겨도 되는 실패로 본다. 그 밖(열기·권한·잠금·I/O 등)은 일시적인 실패라 파일을 건드리지 않는다.
const MOVABLE_LOAD_ERRORS := [ERR_FILE_UNRECOGNIZED, ERR_FILE_CORRUPT, ERR_PARSE_ERROR]

## 마지막 _load() 가 null 을 돌려줄 때, 있는 파일(원본·.tmp)이 모두 옮겨도 되는 실패였는지.
var _last_load_movable := false


static func fault(stage: String) -> void:
	if fault_hook.is_valid():
		fault_hook.call(stage)


func available() -> bool:
	return OS.is_userfs_persistent() and _pass() != ""


## {"ok": 읽기 성공 여부, "value": 값 또는 ""}. 읽기에 실패해도 파일을 지우거나 고치지 않는다.
func read(key: String) -> Dictionary:
	if not available():
		return {"ok": false, "value": ""}
	var cfg := _load()
	if cfg == null:
		return {"ok": false, "value": ""}
	return {"ok": true, "value": str(cfg.get_value(SECTION, key, ""))}


## 값을 쓰고(value 가 "" 이면 지우고) 원본 파일을 다시 읽어 같은 값인지 확인되면 true.
## 기존 파일을 열 수 없으면(다른 기기의 키·손상) 덮어쓰지 않는다 — .unreadable 로 옮겨 보존한 뒤 새 파일로 시작한다.
## 옮기지 못하면 false(호출자가 평문에 쓴다).
func write(key: String, value: String, phase: String) -> bool:
	if not available():
		return false
	var cfg := _load()
	if cfg == null:
		if value == "":
			return false  # 지우기만 하려는 것 — 열 수 없는 파일은 옮기지 않고 그대로 둔다
		if not _last_load_movable:
			# 일시적으로 열지 못했을 수 있다 — 옮기면 다음 실행에서 그 안의 다른 값을 읽지 못한다. 건드리지 않고 평문으로 폴백.
			_warn("보안 파일을 지금 열 수 없어 쓰지 않습니다", key)
			return false
		if not _set_aside_unreadable():
			_warn("보안 파일을 열 수 없고 옮기지도 못해 쓰지 않습니다", key)
			return false
		fault("unreadable:moved")
		cfg = ConfigFile.new()
	if value == "":
		if not cfg.has_section_key(SECTION, key):
			return true
		cfg.erase_section_key(SECTION, key)
	else:
		cfg.set_value(SECTION, key, value)
	var pw := _pass()
	var err := cfg.save_encrypted_pass(TMP_PATH, pw)
	if err != OK:
		_warn("보안 파일 쓰기 실패 (%d)" % err, key)
		_remove_file(TMP_PATH)
		return false
	fault(phase + ":tmp-written")
	if not _holds(TMP_PATH, pw, key, value):
		_warn("보안 파일 확인 실패", key)
		_remove_file(TMP_PATH)
		return false
	fault(phase + ":before-rename")
	if not _replace(TMP_PATH, PATH):
		_warn("보안 파일 교체 실패", key)
		return false
	fault(phase + ":renamed")
	return _holds(PATH, pw, key, value)


## 그 키를 지운다(best-effort).
func remove(key: String) -> void:
	if available():
		write(key, "", "remove")


## 파일 → 설정. 둘 다 없으면 빈 설정, 있는데 하나도 열리지 않으면 null(원본 없이 열 수 없는 .tmp 만 있어도 null).
## null 일 때 _last_load_movable 에 "있는 파일이 모두 옮겨도 되는 실패(MOVABLE_LOAD_ERRORS)인지"를 남긴다.
func _load() -> ConfigFile:
	_last_load_movable = false
	var pw := _pass()
	var tmp_exists := FileAccess.file_exists(TMP_PATH)
	var tmp_err := OK
	if tmp_exists:
		var t := ConfigFile.new()
		tmp_err = _open(t, TMP_PATH, pw, tmp_load_error_override)
		if tmp_err == OK:
			return t
	var cfg := ConfigFile.new()
	if not FileAccess.file_exists(PATH):
		if not tmp_exists:
			return cfg
		_warn("보안 파일(.tmp)을 열지 못했습니다 (%d)" % tmp_err, "")
		_last_load_movable = tmp_err in MOVABLE_LOAD_ERRORS
		return null
	var err := _open(cfg, PATH, pw, load_error_override)
	if err != OK:
		_warn("보안 파일을 열지 못했습니다 (%d)" % err, "")
		_last_load_movable = err in MOVABLE_LOAD_ERRORS and (not tmp_exists or tmp_err in MOVABLE_LOAD_ERRORS)
		return null
	return cfg


static func _open(cfg: ConfigFile, path: String, pw: String, forced: Variant) -> Error:
	if forced != null:
		return forced as Error
	return cfg.load_encrypted_pass(path, pw)


## 열 수 없는 원본(과 열 수 없는 .tmp)을 지우지 않고 옮긴다. 원본이 원래 자리에 남으면 false.
## _load() 가 null 이고 _last_load_movable 일 때만 부른다.
func _set_aside_unreadable() -> bool:
	if FileAccess.file_exists(TMP_PATH):
		var tmp_to := _free_name(TMP_PATH + UNREADABLE_SUFFIX)
		if tmp_to == "" or DirAccess.rename_absolute(TMP_PATH, tmp_to) != OK:
			return false
	if not FileAccess.file_exists(PATH):
		return true
	var to := _free_name(PATH + UNREADABLE_SUFFIX)
	if to == "" or DirAccess.rename_absolute(PATH, to) != OK:
		return false
	_warn("열 수 없는 보안 파일을 %s 로 옮기고 새 파일을 시작합니다" % to.get_file(), "")
	return true


## base 가 비어 있으면 base, 아니면 base.1, base.2 … 중 처음 비어 있는 이름(못 찾으면 "").
static func _free_name(base: String) -> String:
	if not FileAccess.file_exists(base) and not DirAccess.dir_exists_absolute(base):
		return base
	for i in range(1, 1000):
		var p := "%s.%d" % [base, i]
		if not FileAccess.file_exists(p) and not DirAccess.dir_exists_absolute(p):
			return p
	return ""


func _holds(path: String, pw: String, key: String, value: String) -> bool:
	var c := ConfigFile.new()
	if c.load_encrypted_pass(path, pw) != OK:
		return false
	return str(c.get_value(SECTION, key, "")) == value


func _pass() -> String:
	var id: String = OS.get_unique_id() if unique_id_override == null else str(unique_id_override)
	if id == "":
		return ""
	return (id + KEY_SALT).sha256_text()


## src 를 dst 자리로 옮긴다. 플랫폼이 덮어쓰기 rename 을 못 하면 dst 를 지우고 다시 — 그 사이 멈추면
## dst 는 없고 src(.tmp) 는 정상이라 _load 가 .tmp 를 읽는다.
static func _replace(src: String, dst: String) -> bool:
	if DirAccess.rename_absolute(src, dst) == OK:
		return true
	if FileAccess.file_exists(dst):
		DirAccess.remove_absolute(dst)
	return DirAccess.rename_absolute(src, dst) == OK


static func _remove_file(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)


static func _warn(what: String, key: String) -> void:
	push_warning("[BBBase] %s%s" % [what, "" if key == "" else " key=" + key.get_slice(".", 0)])
