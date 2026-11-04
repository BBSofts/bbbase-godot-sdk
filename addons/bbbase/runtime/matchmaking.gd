extends RefCounted
class_name BBBaseMatchmaking
## 대기열 매칭 — 정의별 대기열에 들어가 상대를 기다린다. 서버가 인원을 채우면 매치를 만들어 바로
## 시작한다(좌석 무작위). 그 뒤는 [code]BBBase.matches[/code] 의 get_match / subscribe / move 로 방 코드
## 매치와 똑같이 진행한다. API 키 + 게임유저 토큰 필요.
##
## 상태 data 는 서버 JSON 그대로 — status 로 구분한다:
## [br]· QUEUED  { definition, rating, since, waitedSec, range(허용 레이팅 차 ±), expiresAt, serverTime }
## [br]· MATCHED { definition, matchId, matchedAt, serverTime } — 매칭 뒤 2분 동안만 보인다
## [br]· NONE    { reason("EXPIRED" 또는 null), definition, serverTime }
##
## [codeblock]
## BBBase.matchmaking.status_changed.connect(func(s: Dictionary) -> void:
##     $Label.text = "상대 찾는 중… %d초" % int(s.get("waitedSec", 0)))
## var token := BBBaseCancelToken.new()        # "취소" 버튼에서 token.cancel()
## var res := await BBBase.matchmaking.find_match("tictactoe", token)
## if res.ok and res.data != null:
##     start_game(res.data)                    # matchId
## elif res.error_code == BBBaseErrorCodes.MATCHMAKING_EXPIRED:
##     ask_retry()
## [/codeblock]

## wait_match/find_match 가 상태를 받을 때마다 방출(찾는 중 UI 용).
signal status_changed(status: Dictionary)

## long-poll 최대 대기(초). 서버 상한과 같다.
const MAX_WAIT_SEC := 25
const BACKOFF := [1.0, 2.0, 5.0, 10.0]

var _client: BBBaseClient
var _session: BBBaseSession
var _clock: BBBaseServerClock
var _matches: BBBaseMatches


func _init(client: BBBaseClient, session: BBBaseSession, clock: BBBaseServerClock, matches: BBBaseMatches) -> void:
	_client = client
	_session = session
	_clock = clock
	_matches = matches


## 대기열 입장. 맞는 상대가 이미 있으면 그 자리에서 매치가 만들어져 MATCHED(matchId), 아니면 QUEUED.
## 실패: 403 MATCH_SERVER_ONLY · 409 ALREADY_IN_QUEUE(error_details.definition·since) / ALREADY_IN_WAITING_ROOM /
## ALREADY_IN_MATCH(error_details.matchId — 이어 하기) / MATCH_DEFINITION_INACTIVE · 404 MATCH_DEFINITION_NOT_FOUND.
func enqueue(definition: String) -> BBBaseResult:
	return await _call("POST", "/matchmaking/tickets", {"definition": definition})


## 대기열에서 나가기(멱등). 그 사이 이미 잡혔으면 data.cancelled=false + MATCHED(matchId) — 그 매치로 가면 된다.
func cancel() -> BBBaseResult:
	return await _call("DELETE", "/matchmaking/tickets/me")


## 내 대기열 상태. wait_sec=0 이면 즉시, 아니면 QUEUED 동안 최대 wait_sec(≤25) 기다리다 매칭·만료·취소되는
## 즉시 돌려준다(시간이 다 되면 그때의 QUEUED). 항상 200.
func status(wait_sec := 0, cancel_token: BBBaseCancelToken = null) -> BBBaseResult:
	var w := clampi(wait_sec, 0, MAX_WAIT_SEC)
	return await _call("GET", "/matchmaking/me?wait=%d" % w, null, float(w + 10), cancel_token)


## 매칭될 때까지 long-poll 을 이어 돈다. 성공 data = matchId(String) 또는 null.
## [br]· MATCHED → data = matchId
## [br]· QUEUED → status_changed 를 방출하고 계속 기다린다
## [br]· NONE + reason "EXPIRED" → ok=false, error_code = MATCHMAKING_EXPIRED(다시 넣을지 유저에게 묻기)
## [br]· NONE(취소됐거나 처음부터 없음) → 먼저 matches.mine() 에서 진행 중인 매치를 찾아(재접속 — 매칭 표시는
##   2분 뒤 사라진다) 있으면 그 matchId, 없으면 data = null
## [br]일시 오류는 백오프 후 계속, 그 밖의 오류는 그대로 돌려준다. cancel_token 으로 멈추면 ABORTED
## (티켓은 남는다 — 대기열에서도 빼려면 cancel() 또는 find_match 를 쓴다).
## definition 을 주면 재접속 확인에서 그 정의의 매치만 고른다.
func wait_match(definition := "", wait_sec := MAX_WAIT_SEC, cancel_token: BBBaseCancelToken = null) -> BBBaseResult:
	var def := definition
	var errors := 0
	while true:
		if cancel_token != null and cancel_token.is_cancelled():
			return BBBaseResult.failure(BBBaseErrorCodes.ABORTED, "요청이 취소됐습니다", 0)
		var res := await status(wait_sec, cancel_token)
		if not res.ok:
			if res.error_code != BBBaseErrorCodes.ABORTED and BBBaseClient.is_transient_failure(res):
				await _client.wait_seconds(BACKOFF[mini(errors, BACKOFF.size() - 1)], cancel_token)
				errors += 1
				continue
			return res
		errors = 0
		var st: Dictionary = res.data if res.data is Dictionary else {}
		status_changed.emit(st)
		var s: String = str(st.get("status", ""))
		if def == "" and st.get("definition") is String:
			def = st["definition"]
		if s == "MATCHED":
			return BBBaseResult.success(str(st.get("matchId", "")))
		if s == "QUEUED":
			continue
		if st.get("reason") == "EXPIRED":
			return BBBaseResult.failure(BBBaseErrorCodes.MATCHMAKING_EXPIRED, "대기열 티켓이 만료됐습니다", 0,
				false, "", {"definition": st.get("definition")})
		return await _find_ongoing(def)
	return null  # unreachable


## 입장 + 매칭 대기 한 번에. 성공 data = 시작된(또는 이어 할) matchId, 매칭 전에 취소되면 null.
## [br]· 이미 같은 정의의 대기열에 있으면(ALREADY_IN_QUEUE) 그 티켓을 그대로 기다린다(앱 재시작 뒤 이어 기다리기)
## [br]· 같은 정의의 진행 중 매치가 상한만큼 있으면(ALREADY_IN_MATCH) 그 matchId(이어 하기)
## [br]· cancel_token 으로 멈추면 티켓을 취소한다. 취소 직전에 잡혔으면 그 matchId, 아니면 null
## (잡힌 매치를 버리면 상대가 시간 초과로 이긴다). 만료(MATCHMAKING_EXPIRED)와 그 밖의 오류는 그대로 돌려준다.
func find_match(definition: String, cancel_token: BBBaseCancelToken = null, wait_sec := MAX_WAIT_SEC) -> BBBaseResult:
	var first := await enqueue(definition)
	var res: BBBaseResult
	if first.ok:
		var st: Dictionary = first.data if first.data is Dictionary else {}
		status_changed.emit(st)
		if st.get("status") == "MATCHED":
			return BBBaseResult.success(str(st.get("matchId", "")))
		res = await wait_match(definition, wait_sec, cancel_token)
	elif first.error_code == BBBaseErrorCodes.ALREADY_IN_MATCH and first.error_details.get("matchId") is String:
		return BBBaseResult.success(first.error_details["matchId"])
	elif first.error_code == BBBaseErrorCodes.ALREADY_IN_QUEUE \
			and str(first.error_details.get("definition", definition)) == definition:
		res = await wait_match(definition, wait_sec, cancel_token)
	else:
		return first
	if res.ok or cancel_token == null or not cancel_token.is_cancelled():
		return res
	# 호출자가 그만뒀다 — 대기열에서 뺀다. 그 사이 잡혔으면 그 매치를 돌려준다
	var c := await cancel()
	if c.ok and c.data is Dictionary and c.data.get("status") == "MATCHED":
		return BBBaseResult.success(str(c.data.get("matchId", "")))
	return BBBaseResult.success(null)


## 재접속 확인 — 진행 중(WAITING·ACTIVE) 매치 중 가장 최근 것. 방 코드 대기방(joinCode 있음)은 뺀다.
func _find_ongoing(definition: String) -> BBBaseResult:
	var res := await _matches.mine()
	if not res.ok:
		return res
	if res.data is Array:
		for m in res.data:
			if m is Dictionary and m.get("joinCode") == null \
					and (definition == "" or m.get("definition") == definition):
				return BBBaseResult.success(str(m.get("id", "")))
	return BBBaseResult.success(null)


func _call(method: String, path: String, body: Variant = null, timeout_sec := -1.0,
		cancel_token: BBBaseCancelToken = null) -> BBBaseResult:
	if not _session.is_logged_in():
		return BBBaseResult.failure(BBBaseErrorCodes.NOT_LOGGED_IN, "로그인 후에 호출하세요(BBBase.auth.login_...).", 0)
	var res := await _client.send_project(method, path, body, true, timeout_sec, cancel_token)
	if res.ok and res.data is Dictionary:
		_clock.observe(res.data.get("serverTime"), res.received_at_ms)
	return res
