extends Node
class_name BBBaseClient
## 저수준 HTTP 클라이언트. 헤더 세팅·envelope 파싱·에러를 BBBaseResult 로 변환하는
## 책임만 진다. 보통은 BBBase 파사드를 통해 간접 사용한다.
##
## 호출마다 HTTPRequest 자식 노드를 만들어 await 후 정리한다(간단·동시요청 안전).

## 모든 요청 실패 시 방출(전역 처리/로깅용). 개별 호출은 반환된 BBBaseResult 로 분기.
signal request_failed(result: BBBaseResult)

## 액세스 토큰이 만료돼 refresh 를 시도했으나 서버가 리프레시 토큰을 401 로 거절(만료/폐기/
## 재사용 감지 REFRESH_TOKEN_REUSED)해 세션이 자동 정리됐을 때 방출. provider 로 재로그인 UI 를
## 분기하라("guest"/"google"/...). 보통은 BBBase 파사드의 동명 시그널로 중계돼 게임이 그쪽을 구독한다.
##
## 429·5xx·네트워크 오류로 refresh 가 실패하면 세션을 지우지 않는다(1.14.0+) — 몇 번 재시도한 뒤
## 원 요청의 결과로 그 오류를 돌려준다. 다음 요청에서 다시 refresh 를 시도한다.
signal session_expired(provider: String)

## 운영자가 이 계정을 제재해 서버가 403 USER_BANNED 로 거절했을 때 1회 방출.
## expires_at 은 ISO 8601 문자열이며 ""(빈 문자열)이면 영구 제재. reason 은 운영자 메모("" 가능).
##
## 게임은 이 시그널을 받으면 플레이를 중단하고 정지 안내 화면을 띄워야 한다 — 제재 집행 자체는
## 서버가 하므로(요청이 전부 403) 저장·랭킹·보상은 이미 막혀 있고, 화면 전환은 게임의 몫이다.
##
## SDK 는 토큰을 지우지 않는다: 서버가 제재 중에도 auth/me 는 열어두므로(계정 상태 조회용)
## 세션을 지우면 그 조회 경로까지 막힌다. 또 기간제 제재가 풀렸을 때 재로그인 없이 복구돼야 한다.
signal banned(expires_at: String, reason: String)

var _settings: BBBaseSettings
## 로그인 후 채워지는 게임유저 토큰(레코드 호출 시 Bearer 로 붙음).
## 새 토큰이 들어오면(=로그인 성공) 제재 래치를 푼다 — 기간제 제재가 만료된 뒤 다시
## 로그인하면 같은 세션에서 banned 를 또 받을 수 있어야 하기 때문.
var access_token: String = "":
	set(value):
		access_token = value
		if value != "":
			_banned_emitted = false

## banned 시그널 중복 방출 방지. 게임이 동시에 여러 요청을 날리면 403 이 여러 번 오는데,
## 정지 안내 팝업이 그만큼 뜨면 안 된다(401 refresh single-flight 와 같은 취지).
var _banned_emitted := false
## 401 자동 refresh 를 위임할 인증 객체(BBBaseAuth). init 후 주입된다.
## 순환 생성을 피하려 생성자 대신 setter 로 늦게 연결한다.
var _auth = null

## refresh 단일화(single-flight): 동시에 여러 요청이 401 이 나도 refresh 는 1번만 돈다.
## (refresh 는 리프레시 토큰을 회전시키므로, 동시 refresh 는 뒤늦은 요청이 이미 폐기된
##  토큰을 써 실패→멀쩡한 세션을 오인 로그아웃시키는 stampede 를 유발한다.)
var _refreshing := false
signal _refresh_done(result: BBBaseResult)

## refresh 가 일시적 오류(429/5xx/네트워크)로 실패했을 때 재시도하는 최대 횟수(첫 시도 제외)와
## 재시도 전 대기(초). 오래 붙잡지 않도록 짧게 — 그래도 실패하면 오류를 돌려주고 세션은 유지한다.
const REFRESH_MAX_RETRIES := 2
const REFRESH_RETRY_DELAYS := [1.0, 2.0]


func setup(settings: BBBaseSettings) -> void:
	_settings = settings


## init 시점에 BBBaseAuth 를 주입한다(401 자동 refresh+재시도용).
func set_auth(auth) -> void:
	_auth = auth


func _log(msg: String) -> void:
	if _settings != null and _settings.verbose_logging:
		print("[BBBase] ", msg)


## 프로젝트 스코프 경로(/projects/{pid}{sub_path}) 로 요청.
## timeout_sec 가 0 보다 크면 이 요청만 그 시간 한도를 쓴다(long-poll 용 — 기본은 설정의 request_timeout_seconds).
## cancel 을 주면 [method BBBaseCancelToken.cancel] 로 진행 중인 요청을 끊을 수 있다(결과 error_code = ABORTED).
func send_project(method: String, sub_path: String, body: Variant = null, with_user_token := false,
		timeout_sec := -1.0, cancel: BBBaseCancelToken = null) -> BBBaseResult:
	var path := "/projects/%s%s" % [_settings.active_project_id(), sub_path]
	return await send(method, path, body, with_user_token, timeout_sec, cancel)


## 실시간 sec 초 기다린다(게임 일시정지·time_scale 무관). cancel 이 오면 바로 끝난다.
## 트리 밖이면 기다리지 않는다.
func wait_seconds(sec: float, cancel: BBBaseCancelToken = null) -> void:
	if sec <= 0.0 or not is_inside_tree():
		return
	if cancel != null and cancel.is_cancelled():
		return
	var timer := get_tree().create_timer(sec, true, false, true)
	if cancel == null:
		await timer.timeout
		return
	var gate := _Gate.new()
	timer.timeout.connect(gate.open)
	cancel.cancel_requested.connect(gate.open, CONNECT_ONE_SHOT)
	await gate.opened


## 임의 경로로 요청. 결과는 BBBaseResult.
## 인증 요청(with_user_token)이 401 로 실패하면 액세스 토큰 만료로 보고 refresh 를
## 시도한 뒤 새 토큰으로 원 요청을 1회 재시도한다.
##  - refresh 가 401 로 거절되면(리프레시 토큰 만료/폐기/재사용 감지) 세션을 정리하고
##    session_expired 를 방출한다(게임은 재로그인만 처리하면 됨).
##  - 429·5xx·네트워크 오류면 짧게 재시도하고, 그래도 안 되면 세션은 그대로 두고 그 오류를
##    결과로 돌려준다(res.status 429/5xx 또는 is_network_error). 로그아웃되지 않는다.
func send(method: String, path: String, body: Variant = null, with_user_token := false,
		timeout_sec := -1.0, cancel: BBBaseCancelToken = null) -> BBBaseResult:
	var used_token := access_token
	var res := await _send_once(method, path, body, with_user_token, timeout_sec, cancel)

	# 자동 refresh 대상: 인증 요청이었고, 붙일 토큰이 있었으며, 401 로 거절됐고,
	# refresh 를 위임할 auth 가 연결돼 있을 때. (refresh 자체 호출은 with_user_token=false
	# 라 이 분기를 타지 않아 재귀하지 않는다.) API 키 오류(INVALID_API_KEY)의 401 은
	# 토큰 문제가 아니므로 refresh 하지 않는다.
	if not (with_user_token and _auth != null and access_token != "" \
			and not res.ok and res.status == 401 \
			and res.error_code != BBBaseErrorCodes.INVALID_API_KEY):
		return res

	# 이 요청이 401 을 받는 사이 다른 요청의 refresh 가 이미 끝나 토큰이 바뀌었으면
	# 또 회전하지 말고 새 토큰으로 바로 재시도한다(불필요한 회전·경합 방지).
	if access_token != used_token:
		return await _send_once(method, path, body, true, timeout_sec, cancel)

	var refreshed := await _refresh_once()
	if refreshed.ok:
		# 새 토큰으로 원 요청 1회 재시도
		return await _send_once(method, path, body, true, timeout_sec, cancel)
	# refresh 실패. 401(세션 끝)이면 이미 _refresh_once 안에서 정리·신호됐고,
	# 일시적 오류면 세션은 그대로다 — 어느 쪽이든 refresh 의 실패를 그대로 돌려준다.
	return refreshed


## refresh 를 single-flight 로 1회만 실행하고 결과를 반환한다.
## 이미 진행 중이면 그 결과를 기다려 공유한다(동시 401 stampede 방지).
func _refresh_once() -> BBBaseResult:
	if _refreshing:
		return await _refresh_done  # 진행 중인 refresh 의 결과를 공유

	_refreshing = true
	_log("access token 401 → refresh 시도")
	var sent_refresh_token: String = _auth.current_refresh_token()
	var refreshed: BBBaseResult = await _auth.refresh()
	var attempt := 0
	while not refreshed.ok and is_transient_failure(refreshed) and attempt < REFRESH_MAX_RETRIES:
		var delay: float = REFRESH_RETRY_DELAYS[mini(attempt, REFRESH_RETRY_DELAYS.size() - 1)]
		attempt += 1
		_log("refresh 일시 실패(%s) → %.1f초 뒤 재시도 %d/%d" % [refreshed.error_code, delay, attempt, REFRESH_MAX_RETRIES])
		if is_inside_tree():
			# process_always=true: 게임이 일시정지(제재 팝업 등) 중이어도 대기가 끝나게 한다.
			await get_tree().create_timer(delay, true, false, true).timeout
		refreshed = await _auth.refresh()

	if not refreshed.ok and is_session_dead(refreshed):
		var current: String = _auth.current_refresh_token()
		if current != "" and current != sent_refresh_token:
			# 기다리는 사이 다른 경로(수동 refresh·재로그인)가 이미 새 토큰을 받았다 → 그걸 쓴다.
			# 서버는 같은 토큰의 동시 회전을 하나만 통과시키므로, 진 쪽의 401 로 세션을 지우면 안 된다.
			_log("refresh 401 이지만 세션 토큰이 이미 바뀜 → 새 토큰으로 계속")
			refreshed = BBBaseResult.success(null)
		else:
			# 서버가 리프레시 토큰을 거절(만료/폐기/재사용 감지) → 세션 정리 + 재로그인 신호
			_log("refresh 거절(%s) → 세션 만료 처리" % refreshed.error_code)
			var prov: String = _auth.handle_session_expired()
			session_expired.emit(prov)
	elif not refreshed.ok:
		_log("refresh 실패(%s) → 세션 유지, 오류 반환" % refreshed.error_code)
	_refreshing = false
	_refresh_done.emit(refreshed)
	return refreshed


## refresh 실패가 "세션이 끝났다"는 확정 신호인지. 서버가 401 로 리프레시 토큰을 거절했거나
## (API 키 오류 제외) 로컬에 리프레시 토큰이 아예 없을 때만 true — 이때만 세션을 지운다.
static func is_session_dead(res: BBBaseResult) -> bool:
	if res.ok:
		return false
	if res.error_code == BBBaseErrorCodes.NOT_LOGGED_IN:
		return true
	return res.status == 401 and res.error_code != BBBaseErrorCodes.INVALID_API_KEY


## 잠시 뒤 다시 시도하면 될 수 있는 실패인지(네트워크/타임아웃, 429, 5xx).
static func is_transient_failure(res: BBBaseResult) -> bool:
	if res.ok:
		return false
	return res.is_network_error or res.status == 429 or res.status >= 500


## 실제 1회 요청. refresh/재시도 래핑은 send 가 담당한다.
func _send_once(method: String, path: String, body: Variant = null, with_user_token := false,
		timeout_sec := -1.0, cancel: BBBaseCancelToken = null) -> BBBaseResult:
	if cancel != null and cancel.is_cancelled():
		return _aborted()
	var http := HTTPRequest.new()
	add_child(http)
	if timeout_sec > 0.0:
		http.timeout = timeout_sec
	elif _settings.request_timeout_seconds > 0:
		http.timeout = _settings.request_timeout_seconds

	var headers := PackedStringArray()
	headers.append("X-API-Key: " + _settings.active_api_key())
	headers.append("Content-Type: application/json")
	if with_user_token and access_token != "":
		headers.append("Authorization: Bearer " + access_token)

	var body_str := ""
	if body != null:
		body_str = body if body is String else JSON.stringify(body)

	var url := _settings.normalized_base_url() + path
	_log("%s %s" % [method, path])

	var start_err := http.request(url, headers, _method_enum(method), body_str)
	if start_err != OK:
		http.queue_free()
		return _fail(BBBaseResult.network("요청을 시작할 수 없습니다 (%d)" % start_err))

	# request_completed(result, response_code, headers, body)
	var response: Array
	if cancel == null:
		response = await http.request_completed
	else:
		# 완료와 취소 중 먼저 오는 쪽. cancel_request() 는 request_completed 를 내지 않으므로 직접 끝낸다.
		var gate := _Gate.new()
		http.request_completed.connect(func(r: int, c: int, h: PackedStringArray, b: PackedByteArray) -> void:
			gate.open_with([r, c, h, b]))
		var on_cancel := func() -> void:
			if is_instance_valid(http):
				http.cancel_request()
			gate.open_with([])
		cancel.cancel_requested.connect(on_cancel, CONNECT_ONE_SHOT)
		response = await gate.opened_with
		if cancel.cancel_requested.is_connected(on_cancel):
			cancel.cancel_requested.disconnect(on_cancel)
		if response.is_empty():
			http.queue_free()
			return _aborted()
	http.queue_free()
	var received_ms := Time.get_unix_time_from_system() * 1000.0

	var result_code: int = response[0]
	var status_code: int = response[1]
	var raw: String = (response[3] as PackedByteArray).get_string_from_utf8()

	# ── 연결 자체가 실패(네트워크/타임아웃) ──
	if result_code != HTTPRequest.RESULT_SUCCESS:
		return _fail(BBBaseResult.network("연결 실패 (result=%d)" % result_code))

	# 비-JSON 이면 null. 빈 본문(204 등)은 파싱하지 않는다(엔진이 오류 로그를 남긴다)
	var parsed: Variant = JSON.parse_string(raw) if not raw.is_empty() else null

	# ── HTTP 4xx/5xx 또는 success:false ──
	var success_false: bool = parsed is Dictionary and parsed.get("success") == false
	if status_code >= 400 or success_false:
		var code := "HTTP_%d" % status_code
		var msg := "요청 실패 (%d)" % status_code
		var details: Dictionary = {}
		if parsed is Dictionary and parsed.get("error") is Dictionary:
			var e: Dictionary = parsed["error"]
			code = e.get("code", code)
			msg = e.get("message", msg)
			if e.get("details") is Dictionary:
				details = e["details"]
		return _fail(BBBaseResult.failure(code, msg, status_code, false, raw, details))

	# ── 성공 ──
	var ok_res: BBBaseResult
	if parsed is Dictionary:
		ok_res = BBBaseResult.success(parsed.get("data"), status_code, raw)
	else:
		# 본문이 비었거나(204 등) 비-JSON 성공
		ok_res = BBBaseResult.success(null, status_code, raw)
	ok_res.received_at_ms = received_ms
	return ok_res


func _aborted() -> BBBaseResult:
	return BBBaseResult.failure(BBBaseErrorCodes.ABORTED, "요청이 취소됐습니다", 0)


func _fail(res: BBBaseResult) -> BBBaseResult:
	if res.error_code == BBBaseErrorCodes.USER_BANNED and not _banned_emitted:
		_banned_emitted = true
		var exp: String = ""
		var rsn: String = ""
		# details.expiresAt 은 영구 제재면 JSON null 로 온다 → "" 로 정규화.
		if res.error_details.get("expiresAt") is String:
			exp = res.error_details["expiresAt"]
		if res.error_details.get("reason") is String:
			rsn = res.error_details["reason"]
		_log("USER_BANNED 수신 → banned 방출 (expires_at=%s)" % ("영구" if exp == "" else exp))
		banned.emit(exp, rsn)
	request_failed.emit(res)
	return res


func _method_enum(method: String) -> HTTPClient.Method:
	match method.to_upper():
		"GET": return HTTPClient.METHOD_GET
		"POST": return HTTPClient.METHOD_POST
		"PUT": return HTTPClient.METHOD_PUT
		"DELETE": return HTTPClient.METHOD_DELETE
		"PATCH": return HTTPClient.METHOD_PATCH
		_: return HTTPClient.METHOD_GET


## 시그널 둘 중 먼저 오는 쪽을 기다리는 일회용 문(취소 가능한 대기용). 두 번째부터는 무시한다.
class _Gate extends RefCounted:
	signal opened
	signal opened_with(value: Array)
	var _done := false

	func open() -> void:
		if _done:
			return
		_done = true
		opened.emit()

	func open_with(value: Array) -> void:
		if _done:
			return
		_done = true
		opened_with.emit(value)
