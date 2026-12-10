extends RefCounted
class_name BBBaseAuth
## 게임유저 인증 — 게스트/구글/앱인토스 로그인, 토큰 회전, 로그아웃.
## 모든 메서드는 await 로 BBBaseResult 를 반환한다.
## 성공 시 res.data = { "userId", "accessToken", "refreshToken" }.

var _client: BBBaseClient
var _session: BBBaseSession
## 지금까지의 로그아웃 횟수 — 진행 중인 refresh 가 "로그아웃 때문에" 버려지는지 가른다.
var _logouts := 0


func _init(client: BBBaseClient, session: BBBaseSession) -> void:
	_client = client
	_session = session
	# 영속 세션이 복원돼 있으면 클라이언트에도 토큰을 전파
	if _session.is_logged_in():
		_client.access_token = _session.access_token


func is_logged_in() -> bool:
	return _session.is_logged_in()


func get_user_id() -> String:
	return _session.user_id


## 게스트 로그인. device_id 생략 시 OS.get_unique_id() 사용.
##
## 게스트 비밀값: 서버가 처음 한 번 준 값을 user://bbbase_guest.cfg 에 두고(로그아웃해도 남는다) 다음 로그인부터
## 함께 보낸다 — 게임이 할 일은 없다. 프로젝트가 강제 모드인데 값을 잃은 기기는 res.error_code ==
## "GUEST_SECRET_REQUIRED"(401) — 새 device_id 로 새 게스트를 만들거나 연동한 계정으로 로그인한다.
func login_guest(device_id: String = "") -> BBBaseResult:
	if device_id == "":
		device_id = OS.get_unique_id()
	var project_id := _client.project_id()
	var res := await _login("guest", "auth/guest", _guest_body({"deviceId": device_id}), device_id)
	_keep_guest_secret(res, project_id, device_id)
	return res


## 구글 계정 로그인. 게임이 받은 idToken 을 즉시 전달하라(만료/캐싱 주의).
func login_google(id_token: String) -> BBBaseResult:
	return await _login("google", "auth/google", {"idToken": id_token})


## 앱인토스 로그인.
func login_apps_in_toss(authorization_code: String, referrer: String = "") -> BBBaseResult:
	var body := {"authorizationCode": authorization_code}
	if referrer != "":
		body["referrer"] = referrer
	return await _login("apps-in-toss", "auth/apps-in-toss", body)


func _login(provider: String, path: String, body: Dictionary, device_id: String = "") -> BBBaseResult:
	var res := await _client.send_project("POST", "/" + path, body)
	if res.ok and res.data is Dictionary:
		var d: Dictionary = res.data
		_session.set_session(provider, d.get("userId", ""), d.get("accessToken", ""), d.get("refreshToken", ""), device_id)
		_client.access_token = _session.access_token
	return res


## 지금 세션의 리프레시 토큰(없으면 ""). 자동 refresh 가 경합을 판별할 때 쓴다.
func current_refresh_token() -> String:
	return _session.refresh_token


## 리프레시 토큰으로 액세스 토큰 회전. 보통 401 이후 SDK 가 자동 호출하므로 직접 부를 일은 드물다.
## 실패해도 세션을 지우지 않는다 — 세션 정리는 자동 refresh 가 401 을 받았을 때만 한다.
## 서버는 같은 리프레시 토큰으로 동시에 회전하면 하나만 통과시킨다(나머지는 401).
## 응답을 기다리는 사이 로그아웃·재로그인으로 세션이 바뀌었으면 응답을 저장하지 않고 그대로 돌려준다 —
## 이때 돌려받은 결과(userId·토큰)는 지금 세션이 아니다.
## 버린 이유가 로그아웃이면 그 응답의 리프레시 토큰을 서버에서도 폐기한다(1.17.2+).
func refresh() -> BBBaseResult:
	if _session.refresh_token == "":
		return BBBaseResult.failure(BBBaseErrorCodes.NOT_LOGGED_IN, "리프레시 토큰이 없습니다.", 0)
	var sent := _session.refresh_token
	var logouts_at_send := _logouts
	var res := await _client.send_project("POST", "/auth/refresh", {"refreshToken": sent})
	# 기다리는 사이 다른 경로(로그아웃·재로그인)가 세션을 바꿨으면 그 세션을 옛 계정의 토큰으로 덮어쓰지 않는다(BBSO-757)
	if res.ok and res.data is Dictionary and _session.refresh_token == sent:
		var d: Dictionary = res.data
		_session.update_tokens(d.get("accessToken", ""), d.get("refreshToken", ""))
		_client.access_token = _session.access_token
	elif res.ok and res.data is Dictionary and _logouts != logouts_at_send:
		var discarded: String = res.data.get("refreshToken", "")
		if discarded != "":
			_client.revoke_discarded_token(discarded)  # await 하지 않는다
	return res


## 액세스·리프레시 토큰이 모두 만료돼 자동 복구가 불가능할 때 클라이언트가 호출한다.
## 로컬 세션(디스크 포함)을 정리하고, 정리 직전의 provider 를 돌려줘 재로그인 UI 분기에 쓰게 한다.
## (서버 refresh 토큰은 이미 만료/폐기 상태이므로 서버 호출은 하지 않는다.)
func handle_session_expired() -> String:
	var prov := _session.provider
	_session.clear()
	_client.access_token = ""
	return prov


## 로그아웃 — 서버에 refresh 토큰 무효화 요청 후 로컬 세션 삭제.
## 로컬 정리는 항상 성공으로 간주(서버 실패는 무시).
func logout() -> BBBaseResult:
	var refresh_tok := _session.refresh_token
	_logouts += 1
	_session.clear()
	_client.access_token = ""
	if refresh_tok != "":
		await _client.send_project("POST", "/auth/logout", {"refreshToken": refresh_tok})
	return BBBaseResult.success(null)


# ── 계정 링킹 ────────────────────────────────────────────────
# 현재 로그인된 계정(userId 불변)에 로그인 수단을 추가한다. userId 가 바뀌지 않으므로
# 세이브(레코드)는 그대로 유지되고, 이후 그 수단으로 어느 기기에서든 같은 계정에 로그인할 수 있다.
# 모두 로그인 상태에서 호출해야 한다(미로그인 시 NOT_LOGGED_IN).
# 그 수단이 이미 다른 계정에 묶여 있으면 res.error_code == "IDENTITY_ALREADY_LINKED"(409).
# 상대 계정 id 는 res.error_details.get("conflictUserId") 에서 읽는다. 게스트 신원은 이 기기에 그 기기 ID 의
# 비밀값이 있을 때만 실린다(유예·강제 모드) — 없을 수 있으니 get 으로 읽을 것.

## 현재 계정에 게스트(다른 기기 등) 신원을 추가.
func link_guest(device_id: String = "") -> BBBaseResult:
	if device_id == "":
		device_id = OS.get_unique_id()
	var project_id := _client.project_id()
	var res := await _link(_guest_body({"provider": "GUEST", "deviceId": device_id}))
	_keep_guest_secret(res, project_id, device_id)
	return res


## 현재 게스트 계정에 구글 계정을 연동(가장 흔한 사용처).
func link_google(id_token: String) -> BBBaseResult:
	return await _link({"provider": "GOOGLE", "idToken": id_token})


## 현재 계정에 앱인토스를 연동.
func link_apps_in_toss(authorization_code: String, referrer: String = "") -> BBBaseResult:
	var body := {"provider": "APPS_IN_TOSS", "authorizationCode": authorization_code}
	if referrer != "":
		body["referrer"] = referrer
	return await _link(body)


## 게스트 요청 본문에 저장해 둔 비밀값과 "저장할 수 있음" 표시를 붙인다.
func _guest_body(body: Dictionary) -> Dictionary:
	var secret := _session.load_guest_secret(_client.project_id(), body["deviceId"])
	if secret != "":
		body["guestSecret"] = secret
	if _session.can_store_guest_secret():
		body["supportsGuestSecret"] = true
	return body


## 응답에 새 비밀값이 왔으면 저장하고, 게임이 그대로 출력해도 새지 않게 결과에서 지운다.
func _keep_guest_secret(res: BBBaseResult, project_id: String, device_id: String) -> void:
	if not (res.ok and res.data is Dictionary and res.data.get("guestSecret") is String):
		return
	_session.save_guest_secret(project_id, device_id, res.data["guestSecret"])
	res.data.erase("guestSecret")
	res.raw_body = ""


func _link(body: Dictionary) -> BBBaseResult:
	if not _session.is_logged_in():
		return BBBaseResult.failure(BBBaseErrorCodes.NOT_LOGGED_IN, "로그인 후 링킹할 수 있습니다.", 0)
	return await _client.send_project("POST", "/auth/link", body, true)


## 링크 해제. provider: "GUEST" | "GOOGLE" | "APPS_IN_TOSS".
## 마지막 남은 수단은 해제할 수 없다(CANNOT_UNLINK_LAST).
func unlink(provider: String) -> BBBaseResult:
	if not _session.is_logged_in():
		return BBBaseResult.failure(BBBaseErrorCodes.NOT_LOGGED_IN, "로그인 후 호출하세요.", 0)
	return await _client.send_project("DELETE", "/auth/link/" + provider, null, true)


## 내 계정 정보. res.data = { "userId", "isGuest", "providers": [...] }.
func get_me() -> BBBaseResult:
	if not _session.is_logged_in():
		return BBBaseResult.failure(BBBaseErrorCodes.NOT_LOGGED_IN, "로그인 후 호출하세요.", 0)
	return await _client.send_project("GET", "/auth/me", null, true)


# ── 계정 삭제·내보내기 (1.16.0+) ─────────────────────────────

## 계정 삭제 — 서버 DELETE /auth/me. 즉시 지워지고 되돌릴 수 없다(유예 기간 없음). 진행 중 매치는 서버가
## 기권 처리한다. res.data = { "deletionId", "deletedAt", "forfeitedMatches", "abortedMatches", "leftWaitingRooms" }.
##
## - 확인 UI 는 게임의 몫이다. SDK 는 묻지 않고 바로 지운다 — 부르기 전에 되돌릴 수 없음을 확인받을 것.
## - 게스트 비밀값 모드가 OFF·GRACE 면 deviceId 를 아는 쪽이 그 계정으로 로그인해 삭제까지 할 수 있다 —
##   삭제를 제공하는 게임은 guestSecretMode ENFORCE 를 권장한다.
## - 성공하면 로컬 세션(액세스·리프레시 토큰)과 이 기기의 저장된 게스트 비밀값을 지운다. 기기 ID 는 지우지 않는다 —
##   같은 기기 ID 로 다시 로그인하면 새 계정이고, 그 계정의 비밀값을 새로 받는다.
## - 성공했을 때는 session_expired 를 방출하지 않는다(결과로 안다). 삭제를 기다리는 사이 같은 계정의 다른 요청이
##   401 GAME_USER_DELETED 를 받아도 세션만 조용히 지우고, 삭제가 실패로 끝났을 때만 그때 한 번 방출한다.
## - 비밀값을 지울 기기는 이 세션의 게스트 로그인 기기 ID(1.16.0+ 세션에 저장)다. 세션 값이 있으면 인자는 무시한다.
##   게스트로 로그인한 1.15.x 이하 세션(값 없음)만 device_id 를 넘겨 쓴다. 게스트가 아닌 세션(구글 등)이나 로그인 수단을
##   모르는 세션에서는 인자를 무시하고 비밀값을 지우지 않는다 — 남은 값은 다음 로그인 때 서버가 새 값으로 바꿔 준다.
## - device_id 인자는 그 세션이 게스트 로그인에 쓴 값만 넘긴다. 다른 값을 넘기면 그 기기의 다른 게스트 계정 비밀값이
##   지워져 ENFORCE 에서 그 계정이 잠길 수 있다(SDK 는 비밀값이 어느 계정 것인지 확인할 수 없다).
## - 실패: 403 USER_BANNED(제재 중에는 스스로 못 지운다), 401 GAME_USER_DELETED(이미 삭제됨 — 세션 정리 +
##   session_expired), 429 TOO_MANY_REQUESTS(IP 분당 10회, 자동 재시도 없음). 세션이 끝난 401 은 다른 호출처럼
##   refresh 뒤 한 번 더 시도한다.
func delete_account(device_id: String = "") -> BBBaseResult:
	if not _session.is_logged_in():
		return BBBaseResult.failure(BBBaseErrorCodes.NOT_LOGGED_IN, "로그인 후 호출하세요.", 0)
	# 요청 전에 잡아 둔다 — 응답을 기다리는 사이 다른 요청의 GAME_USER_DELETED 가 세션을 먼저 지울 수 있다
	var deleted_user := _session.user_id
	var session_dev: String = _session.device_id
	var provider: String = _session.provider
	var project_id := _client.project_id()
	_client.begin_deletion(deleted_user)
	var res := await _client.send_project("DELETE", "/auth/me", null, true)
	_client.finish_deletion(deleted_user, res.ok)
	# 세션이 비었거나(그 사이 정리됨) 같은 유저일 때만 정리한다. 그 사이 다른 계정으로 로그인했으면(드묾)
	# 그 세션·비밀값은 두고 아무것도 건드리지 않는다.
	if res.ok and (not _session.is_logged_in() or _session.user_id == deleted_user):
		# 잡아 둔 세션의 기기 ID 가 우선 — 인자는 게스트로 로그인한 옛 세션(기기 ID 없음)에서만 쓴다.
		# 인자가 이기거나 게스트가 아닌 세션에서 쓰이면, 그 기기의 다른 계정 비밀값이 지워져 ENFORCE 에서 잠긴다.
		# 판단이 애매하면 지우지 않는다(남은 값은 다음 로그인 때 서버가 바꾼다).
		var dev: String = session_dev
		if dev == "" and provider == "guest":
			dev = device_id
		if dev != "":
			_session.remove_guest_secret(project_id, dev)
		if _session.is_logged_in():
			_session.clear()
			_client.access_token = ""
	return res


## 내 데이터 내보내기 — 서버 GET /auth/me/export 의 JSON 을 그대로 res.data(Dictionary)로 돌려준다.
## 유저당 60초에 한 번: 넘으면 res.error_code == "RATE_LIMIT_EXCEEDED"(429)이고 res.retry_after_sec() 가 남은 초다.
## SDK 는 자동으로 재시도하지 않는다.
func export_data() -> BBBaseResult:
	if not _session.is_logged_in():
		return BBBaseResult.failure(BBBaseErrorCodes.NOT_LOGGED_IN, "로그인 후 호출하세요.", 0)
	return await _client.send_project("GET", "/auth/me/export", null, true)
