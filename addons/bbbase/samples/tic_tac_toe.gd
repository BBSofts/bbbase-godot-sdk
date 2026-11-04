extends Control
## BBBase 턴제 매치 샘플 — 틱택토 1:1 (방 코드 또는 빠른 매칭).
##
## 사전 준비(운영자):
##   1. 매치 정의 "tictactoe"(2인) 등록 + 규칙 업로드·활성화 — 저장소의 testbed/tic-tac-toe/setup/setup.mjs 가
##      그대로 해 준다(규칙: testbed/tic-tac-toe/rules/tic-tac-toe.js — 행동 place {cell: 0..8}, view.board).
##   2. 프로젝트 매치 기능 스위치가 켜져 있어야 한다(아니면 403 MATCHES_DISABLED).
## 사용: res://bbbase_settings.tres 를 채우고 addons/bbbase/samples/tic_tac_toe.tscn 을 실행한다.
## 창 두 개(=두 기기)를 띄우려면 Debug ▸ Customize Run Instances 로 인스턴스 2개 — 기기 ID 가 같으면
## 같은 게스트가 되므로 이 샘플은 실행마다 새 deviceId 를 쓴다.
##
## 흐름: 게스트 로그인 → [방 만들기] 코드 표시 / [참가] 코드 입력 / [빠른 매칭] 대기열
##       → subscribe 로 판을 그리고 → 내 차례에 칸을 누르면 move → 결과 표시.

const DEFINITION := "tictactoe"

var _status: Label
var _code_edit: LineEdit
var _board_buttons: Array[Button] = []
var _timer_label: Label
var _match_id := ""
var _my_seat := ""
var _last: Dictionary = {}
var _sub: BBBaseMatchSubscription
var _queue_token: BBBaseCancelToken


func _ready() -> void:
	_build_ui()
	BBBase.init()
	if not BBBase.is_initialized():
		_set_status("초기화 실패 — res://bbbase_settings.tres 를 확인하세요")
		return
	# 샘플은 창마다 다른 게스트가 되도록 매번 새 deviceId 를 쓴다(실제 게임은 생략 — 기기 ID 자동).
	var login := await BBBase.auth.login_guest("sample-ttt-" + BBBaseMatches.new_client_move_id())
	if not login.ok:
		_set_status("로그인 실패: [%s] %s" % [login.error_code, login.error_message])
		return
	_set_status("로그인됨 — 방을 만들거나 코드로 참가하세요")
	BBBase.matchmaking.status_changed.connect(func(s: Dictionary) -> void:
		if s.get("status") == "QUEUED":
			_set_status("상대 찾는 중… %d초 (±%d)" % [int(s.get("waitedSec", 0)), int(s.get("range", 0))]))


func _process(_delta: float) -> void:
	# 남은 시간 — 서버 시각 기준(기기 시계가 틀려도 맞는다)
	var left := BBBase.clock.remaining_ms(_last.get("deadlineAt")) if BBBase.is_initialized() else -1
	_timer_label.text = "" if left < 0 or _last.get("status") != "ACTIVE" else "남은 시간 %d초" % ceili(left / 1000.0)


func _on_create() -> void:
	var res := await BBBase.matches.create_room(DEFINITION, {"turnSec": 30})
	if not res.ok:
		_set_status(_err("방 만들기", res))
		return
	_code_edit.text = str(res.data.get("joinCode", ""))
	_set_status("방 코드 %s — 상대에게 알려 주세요(상대가 들어오면 시작)" % _code_edit.text)
	_start(res.data)


func _on_join() -> void:
	var res := await BBBase.matches.join_room(_code_edit.text)
	if not res.ok:
		_set_status(_err("참가", res))
		return
	_start(res.data)


func _on_quick_match() -> void:
	if _queue_token != null:
		_queue_token.cancel()  # 두 번째 누르면 취소
		return
	_queue_token = BBBaseCancelToken.new()
	var res := await BBBase.matchmaking.find_match(DEFINITION, _queue_token)
	_queue_token = null
	if not res.ok:
		_set_status(_err("빠른 매칭", res))
		return
	if res.data == null:
		_set_status("매칭 취소됨")
		return
	var m := await BBBase.matches.get_match(res.data)
	if m.ok:
		_start(m.data)


func _on_leave() -> void:
	if _match_id == "":
		return
	var res := await BBBase.matches.leave(_match_id)
	if not res.ok:
		_set_status(_err("나가기", res))


func _start(view: Dictionary) -> void:
	if _sub != null:
		_sub.stop()
	_match_id = str(view.get("id", ""))
	_my_seat = str(int(view.get("mySeat", -1)))  # JSON 숫자는 float 로 온다 → "1" 로
	_sub = BBBase.matches.subscribe(_match_id)
	_sub.updated.connect(_on_update)
	_sub.finished.connect(_on_finished)
	_sub.failed.connect(func(r: BBBaseResult) -> void: _set_status(_err("구독", r)))


func _on_update(u: Dictionary) -> void:
	_last = u
	var board: Array = u.get("view").get("board", []) if u.get("view") is Dictionary else []
	for i in 9:
		var v: Variant = board[i] if i < board.size() else null
		_board_buttons[i].text = "" if v == null else ("X" if str(v) == "0" else "O")
		_board_buttons[i].disabled = not (u.get("myTurn", false) and v == null)
	if u.get("status") == "WAITING":
		_set_status("상대를 기다리는 중… (방 코드 %s)" % _code_edit.text)
	elif u.get("status") == "ACTIVE":
		_set_status("나는 %s — %s" % ["X" if _my_seat == "0" else "O", "내 차례" if u.get("myTurn") else "상대 차례"])


func _on_finished(u: Dictionary) -> void:
	var ranks: Dictionary = u.get("result").get("ranks", {}) if u.get("result") is Dictionary else {}
	var mine := int(ranks.get(_my_seat, 0))
	var others := ranks.values().filter(func(r: Variant) -> bool: return int(r) == mine).size()
	var text := "중단됨" if u.get("status") == "ABORTED" else ("무승부" if others > 1 else ("승리!" if mine == 1 else "패배"))
	_set_status("끝 — %s" % text)
	for b in _board_buttons:
		b.disabled = true


func _on_cell(i: int) -> void:
	for b in _board_buttons:
		b.disabled = true  # 응답 전 중복 클릭 방지 — 다음 갱신이 다시 켠다
	var res := await BBBase.matches.move(_match_id, "place", {"cell": i}, int(_last.get("seq", -1)))
	if not res.ok:
		var reason := str(res.error_details.get("reason", ""))
		_set_status(_err("두기", res) + ("" if reason == "" else " (%s)" % reason))
		_on_update(_last)


func _err(what: String, r: BBBaseResult) -> String:
	return "%s 실패: [%s] %s" % [what, r.error_code, r.error_message]


func _set_status(t: String) -> void:
	_status.text = t
	print("[ttt] ", t)


func _build_ui() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var box := VBoxContainer.new()
	box.position = Vector2(24, 24)
	add_child(box)
	_status = Label.new()
	box.add_child(_status)
	var row := HBoxContainer.new()
	box.add_child(row)
	_code_edit = LineEdit.new()
	_code_edit.placeholder_text = "방 코드"
	_code_edit.custom_minimum_size = Vector2(120, 0)
	row.add_child(_code_edit)
	for spec in [["방 만들기", _on_create], ["참가", _on_join], ["빠른 매칭/취소", _on_quick_match], ["나가기", _on_leave]]:
		var b := Button.new()
		b.text = spec[0]
		b.pressed.connect(spec[1])
		row.add_child(b)
	_timer_label = Label.new()
	box.add_child(_timer_label)
	var grid := GridContainer.new()
	grid.columns = 3
	box.add_child(grid)
	for i in 9:
		var cell := Button.new()
		cell.custom_minimum_size = Vector2(72, 72)
		cell.disabled = true
		cell.pressed.connect(_on_cell.bind(i))
		grid.add_child(cell)
		_board_buttons.append(cell)
