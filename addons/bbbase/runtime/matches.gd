extends RefCounted
class_name BBBaseMatches
## 턴제 매치 — 방 코드 생성·참가, 내 화면 조회, 상태 변경 long-poll, 행동 제출, 나가기.
## 모든 호출은 API 키 + 게임유저 토큰이 필요하다(로그인 전이면 NOT_LOGGED_IN). 프로젝트의 매치 기능이
## 꺼져 있으면 403 MATCHES_DISABLED. 규칙(판정)은 서버가 돌리고 클라는 "무엇을 하고 싶은지"만 보낸다.
##
## 반환은 BBBaseResult. 화면(data)은 서버 JSON 그대로(camelCase Dictionary):
## [br]· 매치 화면(create_room/join_room/get_match): { id, definition, status(WAITING|ACTIVE|FINISHED|ABORTED),
##   capacity, joinCode(대기방만), players[{seat, gameUserId, rank}], result{ranks}, mySeat, deadlineAt,
##   serverTime, turn{seq, actors, myTurn, view, lastMove}(대기방이면 null) }
## [br]· 진행 스냅샷(wait_events/move/구독 갱신): { seq, status, actors, myTurn, deadlineAt, serverTime,
##   view(규칙이 내 좌석에 보여 주는 것), result, lastMove{seq, seat(null=서버 행동)} }
##
## 응답의 serverTime 으로 [code]BBBase.clock[/code] 을 맞추므로 카운트다운은
## [code]BBBase.clock.remaining_ms(deadlineAt)[/code] 로 그린다.
##
## [codeblock]
## var room := await BBBase.matches.create_room("tictactoe", {"turnSec": 30})
## print("방 코드: ", room.data.joinCode)            # 상대는 await BBBase.matches.join_room(code)
## var sub := BBBase.matches.subscribe(room.data.id)
## sub.updated.connect(func(u: Dictionary) -> void: draw(u.view, u.myTurn))
## sub.finished.connect(func(u: Dictionary) -> void: show_result(u.result))
## ...
## var res := await BBBase.matches.move(room.data.id, "place", {"cell": 4}, current_seq)
## if not res.ok and res.error_code == BBBaseErrorCodes.INVALID_MOVE:
##     print("둘 수 없음: ", res.error_details.get("reason"))
## [/codeblock]

## long-poll 최대 대기(초). 서버 상한과 같다.
const EVENTS_MAX_WAIT_SEC := 25
## 행동 재전송 간격(초) — 네트워크·429·5xx·MATCH_CONFLICT 때 같은 client_move_id 로 다시 보낸다.
const MOVE_RETRY_DELAYS := [1.0, 2.0]

var _client: BBBaseClient
var _session: BBBaseSession
var _clock: BBBaseServerClock
## 진행 중인 구독 — 코루틴이 도는 동안 참조를 붙잡아 둔다(끝나면 뺀다).
var _subs: Array[BBBaseMatchSubscription] = []


func _init(client: BBBaseClient, session: BBBaseSession, clock: BBBaseServerClock) -> void:
	_client = client
	_session = session
	_clock = clock


## 방 만들기(WAITING + 6자리 joinCode). 만든 사람이 좌석 0. 유저당 대기방은 하나
## (409 ALREADY_IN_WAITING_ROOM, error_details.matchId = 기존 방). options 는 규칙 setup 에 그대로 넘어가는
## JSON(2KB 이하, 서버가 신뢰하지 않으므로 규칙이 범위를 자른다). players 0 이면 정의의 matchSize.
func create_room(definition: String, options: Dictionary = {}, players := 0) -> BBBaseResult:
	var body := {"definition": definition}
	if not options.is_empty():
		body["options"] = options
	if players > 0:
		body["players"] = players
	return await _call("POST", "/matches", body)


## 방 코드로 참가(대소문자 무시). 인원이 차면 그 자리에서 시작(ACTIVE). 같은 요청 재전송은 멱등.
## 404 MATCH_NOT_FOUND(코드 없음·이미 시작) · 409 MATCH_FULL / ALREADY_IN_WAITING_ROOM / ALREADY_IN_QUEUE.
func join_room(join_code: String) -> BBBaseResult:
	return await _call("POST", "/matches/join", {"joinCode": join_code.strip_edges()})


## 내 매치 목록(재접속 — 앱을 다시 켰을 때 이어 할 매치 찾기). status "" 면 WAITING + ACTIVE.
## data = 요약 배열 [{ id, definition, status, joinCode, players, result, mySeat, ... }].
func mine(status := "") -> BBBaseResult:
	var path := "/matches/mine"
	if status != "":
		path += "?status=" + status.uri_encode()
	return await _call("GET", path)


## 내 좌석 화면(참가자만 — 아니면 403 NOT_IN_MATCH).
func get_match(match_id: String) -> BBBaseResult:
	return await _call("GET", "/matches/" + match_id.uri_encode())


## 상태 변경 long-poll. seq > after 면 즉시, 아니면 최대 wait_sec(≤25) 기다린다.
## 변화가 없으면 ok=true, data=null(서버 204). 대기방은 after=-1 로 시작(seq 0)을 기다린다.
## 끝난 매치는 after 와 무관하게 즉시 온다. 받은 seq 로 바로 다시 부르면 놓치는 상태가 없다.
func wait_events(match_id: String, after: int, wait_sec := EVENTS_MAX_WAIT_SEC,
		cancel: BBBaseCancelToken = null) -> BBBaseResult:
	if not _session.is_logged_in():
		return _not_logged_in()
	var w := clampi(wait_sec, 0, EVENTS_MAX_WAIT_SEC)
	var path := "/matches/%s/events?after=%d&wait=%d" % [match_id.uri_encode(), after, w]
	var res := await _client.send_project("GET", path, null, true, float(w + 10), cancel)
	if res.ok and res.status == 204:
		res.data = null
	_observe(res)
	return res


## 행동 제출. 좌석은 서버가 토큰으로 정한다(본문에 좌석을 넣지 않는다).
## seq >= 0 이면 엄격 모드 — 서버 seq 와 다르면 409 MATCH_SEQ_MISMATCH(error_details.seq). -1 이면 생략.
## client_move_id 가 ""면 자동 생성한다. 네트워크·429·5xx(RULE_EXECUTION_FAILED 제외)·MATCH_CONFLICT 면
## [b]같은 client_move_id 로[/b] 1초·2초 뒤 다시 보낸다 — 이미 반영됐으면 서버가 재적용 없이
## data.replayed=true 로 현재 화면을 돌려주므로 두 번 반영되지 않는다.
## 성공 data = 진행 스냅샷 + replayed + clientMoveId.
## 실패: 400 INVALID_MOVE(error_details.reason) · 409 NOT_YOUR_TURN / MATCH_NOT_ACTIVE / MATCH_SEQ_MISMATCH.
func move(match_id: String, type: String, args: Variant = null, seq := -1, client_move_id := "") -> BBBaseResult:
	if not _session.is_logged_in():
		return _not_logged_in()
	var cmid := client_move_id if client_move_id != "" else new_client_move_id()
	var body := {"type": type, "clientMoveId": cmid}
	if args != null:
		body["args"] = args
	if seq >= 0:
		body["seq"] = seq
	var path := "/matches/%s/moves" % match_id.uri_encode()
	var attempt := 0
	while true:
		var res := await _client.send_project("POST", path, body, true)
		_observe(res)
		if res.ok:
			if res.data is Dictionary:
				res.data["clientMoveId"] = cmid
			return res
		if not is_resendable(res) or attempt >= MOVE_RETRY_DELAYS.size():
			return res
		await _client.wait_seconds(MOVE_RETRY_DELAYS[attempt])
		attempt += 1
	return null  # unreachable


## 나가기. 대기방이면 자리 비움(마지막이면 방 삭제, data.roomDeleted), 진행 중이면 기권(서버 행동 —
## 2인 규칙이면 상대 승). data = { matchId, left, roomDeleted, match(진행 중이었으면 반영 후 화면) }.
func leave(match_id: String) -> BBBaseResult:
	return await _call("POST", "/matches/%s/leave" % match_id.uri_encode())


## 갱신 구독 — long-poll 을 이어 돌며 seq 가 바뀔 때마다 sub.updated 를 방출하고, 매치가 끝나면
## (FINISHED/ABORTED) sub.finished 를 방출한 뒤 스스로 멈춘다. after 를 생략(-2)하면 먼저 get_match 로
## 현재 화면을 한 번 넘긴다(갱신의 source="get", match=전체 화면). 일시 오류는 1·2·5·10초 백오프 후 계속
## (sub.transient_error), 복구할 수 없는 오류(세션 끝·참가자 아님·방 삭제 등 4xx)면 sub.failed 후 멈춘다.
## 구독은 다음 프레임에 시작하므로 반환 직후 시그널을 연결하면 된다. 끝나면 sub.ended(reason) —
## "finished" / "stopped" / "error". sub.stop() 은 진행 중인 long-poll 도 바로 끊는다.
func subscribe(match_id: String, after := -2, wait_sec := EVENTS_MAX_WAIT_SEC) -> BBBaseMatchSubscription:
	var sub := BBBaseMatchSubscription.new(self, match_id, after, wait_sec)
	_subs.append(sub)
	sub.ended.connect(func(_r: String) -> void: _subs.erase(sub), CONNECT_ONE_SHOT)
	sub._run.call_deferred()
	return sub


## 행동 ID 생성(32자 hex). 재전송을 직접 관리하려면 이 값을 저장해 두고 move 에 넘긴다.
static func new_client_move_id() -> String:
	return Crypto.new().generate_random_bytes(16).hex_encode()


## 끝난 매치 상태인지(FINISHED/ABORTED).
static func is_over(status: Variant) -> bool:
	return status == "FINISHED" or status == "ABORTED"


## 같은 client_move_id 로 다시 보내도 되는 실패인지.
static func is_resendable(res: BBBaseResult) -> bool:
	if res.ok:
		return false
	if res.error_code == BBBaseErrorCodes.MATCH_CONFLICT:
		return true
	if res.error_code == BBBaseErrorCodes.RULE_EXECUTION_FAILED:
		return false  # 규칙 결함 — 다시 보내도 같다
	return BBBaseClient.is_transient_failure(res)


## 매치 화면(GET 응답)을 진행 스냅샷 모양으로. 대기방이면 seq -1.
static func view_to_update(m: Dictionary) -> Dictionary:
	var t: Variant = m.get("turn")
	var turn: Dictionary = t if t is Dictionary else {}
	var result: Variant = m.get("result")
	if result == null:
		result = turn.get("result")
	var deadline: Variant = turn.get("deadlineAt", m.get("deadlineAt"))
	return {
		"seq": int(turn.get("seq", -1)),
		"status": m.get("status", ""),
		"actors": turn.get("actors", []),
		"myTurn": turn.get("myTurn", false),
		"deadlineAt": deadline,
		"serverTime": m.get("serverTime"),
		"view": turn.get("view"),
		"result": result,
		"lastMove": turn.get("lastMove"),
		"source": "get",
		"match": m,
	}


func _client_ref() -> BBBaseClient:
	return _client


func _call(method: String, path: String, body: Variant = null) -> BBBaseResult:
	if not _session.is_logged_in():
		return _not_logged_in()
	var res := await _client.send_project(method, path, body, true)
	_observe(res)
	return res


func _observe(res: BBBaseResult) -> void:
	if not res.ok or not (res.data is Dictionary):
		return
	var d: Dictionary = res.data
	var st: Variant = d.get("serverTime")
	if st == null and d.get("match") is Dictionary:
		st = d["match"].get("serverTime")
	_clock.observe(st, res.received_at_ms)


func _not_logged_in() -> BBBaseResult:
	return BBBaseResult.failure(BBBaseErrorCodes.NOT_LOGGED_IN, "로그인 후에 호출하세요(BBBase.auth.login_...).", 0)
