extends Node
## BBBase SDK 진입점(autoload 싱글톤). 앱 시작 시 [method init] 를 한 번 호출한 뒤
## [code]BBBase.auth[/code] / [code]BBBase.records[/code] / [code]BBBase.leaderboards[/code] /
## [code]BBBase.matches[/code] / [code]BBBase.matchmaking[/code] 로 호출한다.
##
## 예)
## [codeblock]
## BBBase.init()
## await BBBase.auth.login_guest()
## await BBBase.records.save_mine({ "best_time": 4.35, "stars": 120 })
## var me := await BBBase.records.load_mine()
## var top := await BBBase.leaderboards.get_top_entries("LEADERBOARD_ID", 10)
## [/codeblock]

## 서버가 리프레시 토큰을 401 로 거절해(만료·폐기·재사용 감지 REFRESH_TOKEN_REUSED) SDK 가
## 세션을 자동 정리했을 때 방출. 429·5xx·네트워크 오류로 refresh 가 실패하면 방출하지 않고
## 세션도 유지한다(1.14.0+) — 그 오류는 원래 호출의 결과(BBBaseResult)로 돌아온다.
## 요청이 401 GAME_USER_DELETED(계정이 삭제됨)를 받았을 때도 refresh 없이 세션을 정리하고 방출한다(1.16.0+).
## auth.delete_account() 가 성공해 끝난 세션에는 방출하지 않는다.
## 게임은 이 시그널만 구독해 provider 별 재로그인 UI 를 띄우면 된다("guest"/"google"/...).
## provider 가 ""(빈 문자열)이면 로그인 수단 불명이므로 특정 방식으로 자동 로그인하지 말고
## 사용자에게 로그인 수단 선택 UI 를 보여줄 것(잘못된 계정으로의 조용한 전환 방지).
## 평소 401(액세스 토큰 만료)은 SDK 가 조용히 refresh 하므로 게임이 신경 쓸 필요 없다.
signal session_expired(provider: String)

## 운영자가 이 계정을 제재했을 때 방출(서버 403 USER_BANNED). expires_at 이 ""면 영구 제재.
## 게임은 이 시그널을 구독해 플레이를 중단하고 정지 안내를 띄운다 — 서버는 이미 모든 요청을
## 거절하고 있으므로 데이터는 안전하고, 화면 처리만 게임의 몫이다.
##
## [codeblock]
## BBBase.banned.connect(func(expires_at: String, reason: String) -> void:
##     get_tree().paused = true
##     $BanPopup.show_ban(expires_at, reason)  # expires_at == "" → 영구
## )
## [/codeblock]
signal banned(expires_at: String, reason: String)

var settings: BBBaseSettings
var auth: BBBaseAuth
var records: BBBaseRecords
var leaderboards: BBBaseLeaderboards
var leagues: BBBaseLeagues
var mails: BBBaseMails
var logs: BBBaseLogs
var config: BBBaseConfig
var counters: BBBaseCounters
## 턴제 매치(방 코드·long-poll·행동·나가기·구독).
var matches: BBBaseMatches
## 대기열 매칭(enqueue/cancel/status/wait_match/find_match).
var matchmaking: BBBaseMatchmaking
## 서버 시계 추정 — 턴 카운트다운은 clock.remaining_ms(deadlineAt) 로 그린다(매치 응답이 맞춘다).
var clock := BBBaseServerClock.new()

var _client: BBBaseClient
var _session: BBBaseSession


func is_initialized() -> bool:
	return _client != null


## 현재 로그인 상태(편의 접근자).
func is_logged_in() -> bool:
	return auth != null and auth.is_logged_in()


## BBBase 가 발급한 내 게임유저 ID(미로그인이면 "").
func user_id() -> String:
	return auth.get_user_id() if auth != null else ""


## res://bbbase_settings.tres 를 로드해 SDK 를 초기화한다.
## 에디터 메뉴 BBBase ▸ Settings 로 에셋을 먼저 만들어 두어야 한다.
func init() -> void:
	var s := BBBaseSettings.load_from_project()
	if s == null:
		push_error("[BBBase] 설정 에셋을 찾을 수 없습니다. 메뉴 'BBBase ▸ Settings' 로 " +
			"res://bbbase_settings.tres 를 생성하세요.")
		return
	init_with(s)


## 명시적 설정으로 초기화(테스트/멀티환경용).
func init_with(s: BBBaseSettings) -> void:
	if s == null or not s.is_valid():
		push_error("[BBBase] 설정이 비어있습니다. base_url/project_id/api_key 를 확인하세요.")
		return

	settings = s
	_session = BBBaseSession.new(s.persist_session)
	_client = BBBaseClient.new()
	_client.setup(s)
	add_child(_client)
	auth = BBBaseAuth.new(_client, _session)
	# 401 자동 refresh 를 위해 client 에 auth 주입 + 세션 만료 시그널 중계
	_client.set_auth(auth)
	_client.session_expired.connect(func(p: String) -> void: session_expired.emit(p))
	_client.banned.connect(func(exp: String, rsn: String) -> void: banned.emit(exp, rsn))
	records = BBBaseRecords.new(_client, _session)
	leaderboards = BBBaseLeaderboards.new(_client)
	leagues = BBBaseLeagues.new(_client, _session)
	mails = BBBaseMails.new(_client, _session)
	logs = BBBaseLogs.new(_client)
	config = BBBaseConfig.new(_client)
	counters = BBBaseCounters.new(_client, _session)
	matches = BBBaseMatches.new(_client, _session, clock)
	matchmaking = BBBaseMatchmaking.new(_client, _session, clock, matches)

	if s.verbose_logging:
		print("[BBBase] initialized. env=%s, project=%s, restoredSession=%s" % [s.active_environment_name(), s.active_project_id(), _session.is_logged_in()])
