extends RefCounted
class_name BBBaseMatchSubscription
## [method BBBaseMatches.subscribe] 가 돌려주는 구독. long-poll 을 이어 돌며 시그널로 갱신을 알린다.
##
## [codeblock]
## var sub := BBBase.matches.subscribe(match_id)
## sub.updated.connect(_on_update)        # seq 가 바뀔 때마다(첫 갱신은 현재 화면)
## sub.finished.connect(_on_finished)     # FINISHED/ABORTED — 이 뒤 구독은 스스로 멈춘다
## sub.failed.connect(func(res: BBBaseResult) -> void: push_warning(res.error_code))
## ...
## sub.stop()                             # 화면을 떠날 때(진행 중인 long-poll 도 바로 끊는다)
## var reason: String = await sub.ended   # "finished" / "stopped" / "error"
## [/codeblock]

## 새 화면(진행 스냅샷 + source "get"|"events"). 첫 갱신(source="get")에는 match(전체 화면)도 들어 있다.
signal updated(update: Dictionary)
## 매치가 끝났다(FINISHED/ABORTED). update.result.ranks 가 좌석별 순위. updated 다음에 방출된다.
signal finished(update: Dictionary)
## 일시 오류(네트워크·429·5xx) — 구독은 백오프 후 계속된다.
signal transient_error(result: BBBaseResult)
## 복구할 수 없는 오류(세션 끝·참가자 아님·매치 없음 등 4xx) — 구독이 멈춘다.
signal failed(result: BBBaseResult)
## 구독이 끝났다. reason = "finished" / "stopped" / "error".
signal ended(reason: String)

const BACKOFF := [1.0, 2.0, 5.0, 10.0]

var match_id: String
## 마지막으로 받은 seq(시작 전이면 -1).
var seq := -1
## 마지막 갱신(아직 없으면 빈 Dictionary).
var last: Dictionary = {}
## 끝난 이유("" = 아직 도는 중).
var end_reason := ""

var _matches: BBBaseMatches
var _after: int
var _wait_sec: int
var _cancel := BBBaseCancelToken.new()


func _init(matches: BBBaseMatches, p_match_id: String, after: int, wait_sec: int) -> void:
	_matches = matches
	match_id = p_match_id
	_after = after
	_wait_sec = wait_sec
	if after >= -1:
		seq = after


func is_running() -> bool:
	return end_reason == ""


## 구독을 멈춘다(진행 중인 long-poll 도 바로 끊는다). 이미 끝났으면 아무것도 안 한다.
func stop() -> void:
	_cancel.cancel()


func _run() -> void:
	var errors := 0
	var need_initial := _after < -1
	while not _cancel.is_cancelled():
		var res: BBBaseResult
		if need_initial:
			res = await _matches.get_match(match_id)
		else:
			res = await _matches.wait_events(match_id, seq, _wait_sec, _cancel)
		if _cancel.is_cancelled():
			break
		if not res.ok:
			if _is_fatal(res):
				failed.emit(res)
				_finish("error")
				return
			transient_error.emit(res)
			await _matches._client_ref().wait_seconds(BACKOFF[mini(errors, BACKOFF.size() - 1)], _cancel)
			errors += 1
			continue
		errors = 0
		var u: Dictionary
		if need_initial:
			need_initial = false
			u = BBBaseMatches.view_to_update(res.data)
		elif res.data is Dictionary:
			var d: Dictionary = res.data
			if int(d.get("seq", -1)) <= seq and not BBBaseMatches.is_over(d.get("status")):
				continue
			u = d.duplicate()
			u["source"] = "events"
		else:
			continue  # 204 — 바로 다시
		last = u
		seq = int(u.get("seq", seq))
		updated.emit(u)
		if BBBaseMatches.is_over(u.get("status")):
			finished.emit(u)
			_finish("finished")
			return
	_finish("stopped")


func _finish(reason: String) -> void:
	if end_reason != "":
		return
	end_reason = reason
	ended.emit(reason)


## 구독을 계속해도 소용없는 오류: 세션 없음·취소·4xx(429 제외).
static func _is_fatal(res: BBBaseResult) -> bool:
	if res.error_code == BBBaseErrorCodes.NOT_LOGGED_IN or res.error_code == BBBaseErrorCodes.ABORTED:
		return true
	if BBBaseClient.is_transient_failure(res):
		return false
	return res.status >= 400 and res.status < 500
