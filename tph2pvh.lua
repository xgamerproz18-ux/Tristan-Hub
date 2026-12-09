--!nocheck
-- Tristan Hub (RollBrawl)
-- Game: RollBrawl, PlaceId 127888232241302, Universe 10774764208. Built from dump ShiroNekoDump_127888232241302_20261205_185958.
-- Version: 1.4.8 (Auction: auto-bid up to 3 item names each with a max price, BUY NOW, a gems-held budget, and CLAIM ALL on the auction mail - ported from v1.5.1; nothing else changed.)
--   1.4.7: (Anti-AFK uses clicks instead of a jump: VirtualUser left+right clicks plus a VirtualInputManager mouse-move, a lower-level input path.)
--   1.4.5: (Anti-AFK now also nudges every 60 s, not only on the Idled event, so the ~15-20 min idle disconnect is actually prevented.)
--   1.4.4: (Worker supervisor: the main loop is crash-wrapped with a heartbeat, and if it ever stops while the game is still up it is restarted - recovers "only the script stopped". Cannot help if the executor unloads the whole script.)
--   1.4.3: (Anti-AFK is now a switch in Settings > System, on by default; keeps the session from being disconnected after ~20 min of no input).
--   1.4.2: (Anti-AFK: keeps the session from being disconnected after ~20 min of no input).
--   1.4.1: (fast summon: OFF always works, waits for the gems to change, pauses when the game lags, extra gap).
--   1.4.0: (Auto best team by the game's own power).
--   1.3.1: (long runs: jobs inline in one thread, no Client.* requires, expired entries pruned, memory on Home).
--   1.3.0: (raid party: host / join / pet vote; knocked out: TRY AGAIN).
--   1.2.0: (window first, game modules loaded after it with time limits, lists filled after; Auto guild rewards + guild boss; event inspector; Stop All & Close; open/close key).
--   1.1.2: (each tab is built on its own thread; a step that errors or never finishes is named in that tab and on Home).
--   1.1.1: (each tab of the window is built on its own: an error shows in that tab, the rest still works).
--   1.1.0: (Auto Raid, Auto Element Rush, team per mode, auto claim rewards, Discord webhook).
--   1.0.0: first build: Auto World Boss, Auto Boss Rush, Auto Story, Fast summon, Focus the boss.
--
-- Remote contracts (copied from the game's own client calls in the dump; nothing made up):
--   Remotes.WorldBoss  RF  ("view")    -> {ok, hp, max, mine, place, top, dead, e}       (WorldBossUI.load)
--                          ("fight")   -> {ok, msg}                                       (WorldBossUI FIGHT button)
--                          ("again") / ("quit")                                           (GuildUI result window when gboss.world)
--                          ("openbag") -> {ok, msg, item}                                 (UI openWbBag)
--   Remotes.Story      RF  ("start", stageN, diffId) / ("leave")                           (StoryUI FIGHT! / result window)
--   Remotes.Rush       RF  ("start", rushId) / ("continue") / ("quit") / ("leave")         (BossRushUI)
--   Remotes.Roll       RF  (count, bannerId|nil, nil|"free", featuredKey|nil, tierId|nil)  (UI.DoRoll; featured only for the standard banner)
--   Remotes.Raid       RF  ("create", diffIdx, bossKey) / ("start") / ("back") / ("leave")         (RaidUI create(), result window, lobby)
--   Remotes.Raid       RF  ("list") -> {parties={{id,leader,boss,diff,n}}} / ("join", id) / ("vote", owner)   (RaidUI pageJoin, vote page)
--   Remotes.Party      RE  server -> client (kind, party): "closed" or {state="lobby"/"vote"/"fight", leader, members, cands, votes, voteT}
--   Remotes.Revive     RF  ("again")  (ReviveUI TRY AGAIN; offer = Battle "rvoffer" {op="offer", raid, leader, tries})
--   Remotes.SetTeam    RE  FireServer({heroKey,...})  (UI.CommitTeam for the active slot; the game restarts the wave)
--   Remotes.Elem       RF  ("start", bossKey) / ("leave")                                   (ElemRushUI FIGHT / result window)
--   Remotes.TeamSlot   RE  FireServer(slot)                                                 (UI.UseTeamSlot with the team window closed)
--   Remotes.Guild      RF  ("view") / ("checkin") / ("claim") / ("quest", id) / ("bossclaim") / ("bossstart") / ("bossagain") / ("bossquit")  (GuildUI)
--   Remotes.Claim      RF  ("daily") / ("all") / ("bonus") / ("milestone", id)              (Menus reward pages)
--   Remotes.Target     RE  FireServer(foeId)                                               (Field.OnTap: focus the team on one enemy)
--   Remotes.Setting    RE  ("storyAuto", true|"repeat"|false) / ("speed", n) / ("auto", bool)
--   Remotes.Battle     RE  server -> client (kind, payload): read only (state, wave, storyend, rushwin, rushend, gbossend, target, die)
--   Remotes.Data       RE  server -> client: the whole player data table, read only
-- Server rules read from Shared.Defs: Roll is taken at most once per SummonWait(count) (1 s, x50: 2 s); "too fast" replies are retried.
-- Rules of the hub (Tristan blueprint): no remote at load, one request per system, a timeout is UNCONFIRMED (no blind resend),
-- switches that spend (Auto summon) are never saved ON, webhook links never in code.

(function()
local VERSION="1.4.7"
local ENV=(type(getgenv)=="function" and getgenv()) or _G
if type(ENV.TristanRB)=="table" and type(ENV.TristanRB.Stop)=="function" then pcall(ENV.TristanRB.Stop) end
local HUB={}
ENV.TristanRB=HUB

local Players=game:GetService("Players")
local RS=game:GetService("ReplicatedStorage")
local Http=game:GetService("HttpService")
local LP=Players.LocalPlayer
while not LP do task.wait(.1); LP=Players.LocalPlayer end
local PLACE_ID=game.PlaceId
local UID=LP.UserId
local PID_S=string.format("%d",PLACE_ID); local UID_S=string.format("%d",UID)
local PRE="TristanHub_"..PID_S.."_"..UID_S.."_"
local CFGFILE=PRE.."Config.json"
local SELF_FILE="TristanHub_"..PID_S..".lua"
local unpack=table.unpack or unpack
local function pack(...) return {n=select("#",...),...} end
local clock=os.clock

local function fileExists(p) local ok,r=pcall(function() return type(isfile)=="function" and isfile(p) end); return ok and r==true end
local function jdec(s) local ok,r=pcall(function() return Http:JSONDecode(s) end); if ok then return r end; return nil end
local function jenc(t) local ok,r=pcall(function() return Http:JSONEncode(t) end); if ok then return r end; return nil end
local function clone(v) if type(v)~="table" then return v end; local o={}; for k,x in pairs(v) do o[k]=clone(x) end; return o end
local function clamp(x,a,b) x=tonumber(x) or a; if x<a then return a end; if x>b then return b end; return x end
local function oneOf(v,list,def) for _,x in ipairs(list) do if v==x then return v end end; return def end

-- ===================== config =====================
local D={
    Lang="TH", MenuKey="RightControl", UIStart="Open", Rerun=true, AntiAFK=true,
    AutoWB=false, WBAgain=true, WBLeaveStory=true, WBBags=false, WBDelay=2,
    AutoRush=false, RushId="bijuu", RushBank=0, RushLeaveStory=true, RushDelay=2,
    AutoStory=false, StoryPick="Continue", StoryStage="1-1", StoryDiff=1, StoryAfter="Next", StoryLeaveWait=120,
    FocusBoss=false, FocusElite=false,
    AutoRaid=false, RaidBoss="raid_gun", RaidDiff=1, RaidRepeat=true, RaidDelay=3,
    RaidStyle="Solo", PartyMin=4, PartyWait=60, JoinWait=120, JoinBoss=true, JoinFallback="Wait", PartyVote="Mine",
    AutoRetry=false, RetryDelay=1,
    AutoBest=false, BestMargin=2,
    AutoER=false, ERBosses={}, ERLeave=true, ERDelay=2,
    TeamWB=0, TeamRush=0, TeamRaid=0, TeamStory=0, TeamInf=0,
    AutoClaim=false, AutoGuild=false, AutoGBoss=false, GBLeave=true, TeamGBoss=0, GBDelay=2,
    Schema=2,
    HookOn=false, Webhook="", HookPing="", HookSumAt="Mythic", HookWB=true, HookRush=true, HookRaid=true, HookER=false,
    SumGap=1.5,
    AutoAuction=false, AucRules={{q="",max=0},{q="",max=0},{q="",max=0}}, AucBuyNow=true, AucMail=false, AucBudget=0, AucEndMin=0, AucEvery=15,
    AutoSummon=false, SumBanner="", SumCount=50, SumTier="normal", SumKeep=0, SumStopAt="Mythic", SumStopChars={}, SumMax=0,
    Folded={},
}
local SPEND={"AutoSummon","AutoAuction"} -- rule 4: never ON after a restart
local S={}
local function loadcfg()
    local c=nil
    if fileExists(CFGFILE) then local ok,txt=pcall(readfile,CFGFILE); if ok and type(txt)=="string" then c=jdec(txt) end end
    if type(c)~="table" then c={} end
    for k,v in pairs(D) do if type(c[k])~=type(v) then c[k]=clone(v) end end
    for k in pairs(c) do if D[k]==nil then c[k]=nil end end
    c.Lang=oneOf(c.Lang,{"TH","EN"},"TH")
    c.UIStart=oneOf(c.UIStart,{"Open","Hidden"},"Open")
    c.WBDelay=clamp(c.WBDelay,0,15); c.RushDelay=clamp(c.RushDelay,0,15)
    c.RushBank=math.floor(clamp(c.RushBank,0,10))
    c.StoryPick=oneOf(c.StoryPick,{"Continue","Stage"},"Continue")
    c.StoryAfter=oneOf(c.StoryAfter,{"Next","Repeat","Off"},"Next")
    c.StoryDiff=math.floor(clamp(c.StoryDiff,1,4))
    c.StoryLeaveWait=clamp(c.StoryLeaveWait,20,600)
    c.SumCount=oneOf(c.SumCount,{1,10,50},50)
    c.SumTier=oneOf(c.SumTier,{"normal","gold","diamond"},"normal")
    c.SumGap=clamp(c.SumGap,0,10)
    c.SumKeep=math.floor(clamp(c.SumKeep,0,1e12)); c.SumMax=math.floor(clamp(c.SumMax,0,100000))
    c.SumStopAt=oneOf(c.SumStopAt,{"Off","Epic","Legendary","Mythic","Secret"},"Mythic")
    c.HookSumAt=oneOf(c.HookSumAt,{"Off","Epic","Legendary","Mythic","Secret"},"Mythic")
    c.RaidDiff=math.floor(clamp(c.RaidDiff,1,5)); c.RaidDelay=clamp(c.RaidDelay,0,15); c.ERDelay=clamp(c.ERDelay,0,15)
    for _,k in ipairs({"TeamWB","TeamRush","TeamRaid","TeamStory","TeamInf"}) do c[k]=math.floor(clamp(c[k],0,5)) end
    local ers={}
    for _,k in ipairs(c.ERBosses) do if type(k)=="string" and #ers<20 then ers[#ers+1]=k end end
    c.ERBosses=ers
    if type(c.Webhook)~="string" or not (string.find(c.Webhook,"^https://discord%.com/api/webhooks/") or string.find(c.Webhook,"^https://discordapp%.com/api/webhooks/") or string.find(c.Webhook,"^https://ptb%.discord%.com/api/webhooks/") or string.find(c.Webhook,"^https://canary%.discord%.com/api/webhooks/")) then c.Webhook="" end
    c.HookPing=string.match(tostring(c.HookPing),"^%d+$") or ""
    local chars={}
    for _,k in ipairs(c.SumStopChars) do if type(k)=="string" and #chars<80 then chars[#chars+1]=k end end
    c.SumStopChars=chars
    local fold,n={},0
    for k,v in pairs(c.Folded) do if type(k)=="string" and type(v)=="boolean" and n<200 then fold[k]=v; n=n+1 end end
    c.Folded=fold
    c.RaidStyle=oneOf(c.RaidStyle,{"Solo","Host","Join"},"Solo"); c.JoinFallback=oneOf(c.JoinFallback,{"Wait","Host","Solo"},"Wait")
    c.PartyVote=oneOf(c.PartyVote,{"Mine","Leader"},"Mine")
    c.PartyMin=math.floor(clamp(c.PartyMin,2,4)); c.PartyWait=clamp(c.PartyWait,10,600); c.JoinWait=clamp(c.JoinWait,20,600); c.RetryDelay=clamp(c.RetryDelay,0,10)
    c.BestMargin=clamp(c.BestMargin,0,50)
    c.GBDelay=clamp(c.GBDelay,0,15); c.TeamGBoss=math.floor(clamp(c.TeamGBoss,0,5))
    c.MenuKey=oneOf(c.MenuKey,{"RightControl","LeftControl","RightShift","LeftAlt","Insert","F1","K"},"RightControl")
    if (tonumber(c.Schema) or 1)<2 then c.Schema=2 end -- 1 -> 2: only new keys (defaults above), nothing renamed
    for _,k in ipairs(SPEND) do c[k]=false end
    return c
end
S=loadcfg()

-- R = state while running (never saved)
local R={Run=true,Ready=false,Hydrating=false,Conns={},Inv={},StartAt=clock(),Mode="unknown",ModeAt=0,ModeSeq=0,WaitUntil=0,ModeNext=0,
    Results=nil,RushWin=nil,Data=nil,LastError="",LastAct="",Foes={},
    WB={view=nil,viewAt=-1e9,waitUntil=0,fights=0,note="",dmg=0,skipEpoch=nil},
    Rush={waitUntil=0,runs=0,note="",clears=0},
    Story={waitUntil=0,wins=0,losses=0,note="",wantSince=nil,last=nil},
    Sum={on=false,n=0,next=0,note="",got={},tooFast=0,pulled=0,lastStop=""},
    Bags={next=0,n=0,prev=nil,sentAt=0,note=""},
    Focus={cur=nil,want=nil,at=0,tries=0,sent=0,note=""},
    Raid={waitUntil=0,runs=0,wins=0,note="",lobby=false,needLeave=false,fails=0,hostAt=nil,joinedAt=nil,joinId=nil,skip={},voted=nil,parties=nil},
    Auc={note="",next=0,rule=0,seen={},bids=0,buys=0,lastBid={},mailNext=0,mailN=0,mailGems=0,mailNote="",mailPrev=nil},
    Party=nil,Revive=nil,Best={note="",next=0,sentAt=nil,want=nil,n=0,preview=""},Retry={n=0,note="",tries=0,sentAt=0},
    ER={waitUntil=0,runs=0,wins=0,note="",skip={},cur=nil},
    Team={want=nil,at=0,note="",kept=nil},LeaveSince=nil,
    Claim={next=0,n=0,note="",cool={}},Stage="",
    Guild={view=nil,viewAt=-1e9,note="",n=0,cool={},waitUntil=0,fights=0},
    Insp={on=false,list={},until_=0,note=""},
    Hook={queue={},next=0,sent=0,note=""}}
HUB.R=R; HUB.S=S

local SaveSeq=0
local function writeConfig()
    if type(writefile)~="function" then return end
    local out={}
    for k in pairs(D) do out[k]=S[k] end
    for _,k in ipairs(SPEND) do out[k]=false end
    local txt=jenc(out)
    if txt then pcall(writefile,CFGFILE,txt) end
end
local function save()
    if not R.Ready or R.Hydrating then return end
    SaveSeq=SaveSeq+1; local t=SaveSeq
    task.delay(.5,function() if R.Run and t==SaveSeq then writeConfig() end end)
end
HUB.writeConfig=writeConfig

-- ===================== language =====================
local function isTH() return S.Lang=="TH" end
local TH={
    ["Home"]="หน้าแรก",["Status"]="สถานะ",["Farm"]="ฟาร์ม",["World Boss"]="World Boss",["Boss Rush"]="Boss Rush (ตีบอส)",["Story"]="เนื้อเรื่อง",
    ["Battle"]="ในการต่อสู้",["Summon"]="สุ่มตัว",["Settings"]="ตั้งค่า",["System"]="ระบบ",
    ["Auto World Boss"]="ลง World Boss อัตโนมัติ",
    ["Fight the World Boss whenever he is up and not beaten. Goes from Infinite mode by itself."]="ตี World Boss ทุกครั้งที่บอสอยู่และยังไม่ตาย ออกจากโหมด Infinite ไปเองเลย",
    ["Fight again while he lives"]="ตีซ้ำตอนบอสยังไม่ตาย",
    ["After your team falls, press FIGHT AGAIN while the boss is still alive (the game lets you fight him as often as you like)."]="ทีมตายแล้วกด FIGHT AGAIN ต่อเลยถ้าบอสยังไม่ตาย (เกมให้ตีได้ไม่จำกัด)",
    ["Leave Story for the World Boss"]="ออกจากเนื้อเรื่องไปตี World Boss",
    ["When the boss comes while you are in a story stage: leave at the stage result (or after the wait below) and fight him."]="ถ้าบอสมาตอนอยู่ในด่านเนื้อเรื่อง จะออกตอนจบด่าน (หรือหลังรอตามเวลาด้านล่าง) แล้วไปตีบอส",
    ["Open World Boss loot bags"]="เปิดถุงรางวัล World Boss",
    ["Opens the loot bags the World Boss gave you, one at a time."]="เปิดถุงรางวัล World Boss ทีละถุง",
    ["Seconds before pressing on the result"]="รอกี่วิก่อนกดในหน้าสรุปผล",
    ["Auto Boss Rush"]="ลง Boss Rush อัตโนมัติ",
    ["Starts the Boss Rush when the beasts are not resting. Goes from Infinite mode by itself."]="เริ่ม Boss Rush เมื่อบอสพักเสร็จ ออกจากโหมด Infinite ไปเอง",
    ["Rush"]="Rush",
    ["Bank after beast (0 = never)"]="หยุดเก็บเพชรหลังบอสตัวที่ (0 = ตีต่อจนจบ)",
    ["Between beasts the hub presses CONTINUE. With a number, it presses QUIT & BANK once that many beasts are down."]="ระหว่างบอสแต่ละตัวฮับจะกด CONTINUE ถ้าตั้งตัวเลขไว้ จะกด QUIT & BANK เมื่อล้มบอสครบจำนวนนั้น",
    ["Leave Story for the Boss Rush"]="ออกจากเนื้อเรื่องไปลง Boss Rush",
    ["When the rush is ready while you are in a story stage: leave at the stage result (or after the wait) and start it."]="ถ้า Rush พร้อมตอนอยู่ในด่านเนื้อเรื่อง จะออกตอนจบด่าน (หรือหลังรอ) แล้วเริ่ม Rush",
    ["Auto Story"]="ลงเนื้อเรื่องอัตโนมัติ",
    ["Starts a story stage from Infinite mode. The game's own story auto then goes on stage after stage."]="เริ่มด่านเนื้อเรื่องจากโหมด Infinite แล้วให้ระบบออโต้ของเกมเล่นด่านต่อไปเรื่อย ๆ",
    ["Stage"]="ด่าน",["Which stage"]="เลือกด่าน",
    ["Continue = the game's next stage to clear. Pick = the stage code below."]="ด่านถัดไป = ด่านที่เกมบอกว่ายังไม่ผ่าน / เลือกเอง = ใช้รหัสด่านด้านล่าง",
    ["Continue"]="ด่านถัดไป (ตามเกม)",["Pick"]="เลือกเอง",
    ["Stage code (chapter-stage)"]="รหัสด่าน (บท-ด่าน)",["e.g. 3-5"]="เช่น 3-5",
    ["Difficulty"]="ความยาก",
    ["After a stage"]="หลังจบด่าน",
    ["Next = map after map until you lose. Repeat = the same stage again and again. Off = back to Infinite, the hub starts again."]="ด่านถัดไป = เล่นต่อไปเรื่อย ๆ จนแพ้ / เล่นซ้ำ = ด่านเดิมวนไป / ปิด = กลับ Infinite แล้วฮับเริ่มใหม่",
    ["Next"]="ด่านถัดไป",["Repeat"]="เล่นด่านเดิมซ้ำ",["Off"]="ปิด",
    ["Max wait in a stage before leaving (s)"]="รอในด่านได้นานสุดก่อนออก (วิ)",
    ["Only used when the World Boss / Boss Rush wants you and the stage result has not come yet."]="ใช้เฉพาะตอน World Boss / Boss Rush รออยู่ แต่ด่านยังไม่จบ",
    ["Focus the boss"]="ตีบอสก่อน",
    ["Taps the boss of every wave for you, so the whole team hits it (an enemy with taunt still pulls them)."]="แตะบอสของทุกเวฟให้ ทีมจะรุมตีบอส (ศัตรูที่มี taunt ยังดึงไปได้)",
    ["Focus elites too"]="ตีตัว Elite ก่อนด้วย",
    ["When there is no boss in the wave, focus an elite enemy."]="ถ้าเวฟนั้นไม่มีบอส จะโฟกัสตัว Elite แทน",
    ["Battle speed: set to max"]="ตั้งความเร็วต่อสู้สูงสุด",
    ["Sends the game's speed setting with the highest speed your account has (2x free, 3x with the pass)."]="ตั้งความเร็วสูงสุดที่ไอดีใช้ได้ (ฟรี 2x, มีพาส 3x)",
    ["Auto specials: on"]="เปิดใช้ท่าพิเศษอัตโนมัติ",
    ["Turns the game's AUTO (specials) on."]="เปิดปุ่ม AUTO ท่าพิเศษของเกม",
    ["Fast summon"]="สุ่มไว",
    ["Summons straight away with no reveal animation, as fast as the server takes it (x50 every 2 s). Never saved ON."]="สุ่มทันทีไม่ต้องดูแอนิเมชัน เร็วเท่าที่เซิร์ฟรับ (x50 ทุก 2 วิ) ไม่จำค่าเปิดข้ามรอบ",
    ["Banner"]="ตู้",["(standard)"]="(ตู้ปกติ)",["Pulls per request"]="จำนวนต่อครั้ง",
    ["Luck"]="ระดับลัค",["normal"]="ปกติ",["gold"]="Gold",["diamond"]="Diamond",
    ["Keep gems"]="เก็บเพชรไว้อย่างน้อย",["Stops before gems would go under this number."]="หยุดก่อนเพชรจะต่ำกว่าจำนวนนี้",
    ["Stop at rarity"]="หยุดเมื่อได้ระดับ",["Stops when a champion of this rarity or higher comes."]="หยุดเมื่อได้ตัวระดับนี้หรือสูงกว่า",
    ["Stop on these champions"]="หยุดเมื่อได้ตัวเหล่านี้",
    ["Max requests (0 = no limit)"]="จำนวนครั้งสูงสุด (0 = ไม่จำกัด)",
    ["Refresh lists"]="รีเฟรชรายการ",["Free summon (daily)"]="สุ่มฟรีรายวัน",
    ["Uses the free daily x10 when it is ready."]="ใช้สุ่มฟรี x10 รายวันถ้าพร้อม",
    ["Language"]="ภาษา",["Window when the hub starts"]="หน้าต่างตอนเริ่ม",["Open"]="เปิด",["Hidden"]="ซ่อน",
    ["Re-run after teleport"]="รันสคริปต์ต่อหลังวาป",
    ["Runs the hub again after the game rejoins you (AFK rejoin). Needs the script saved as the file named on the button below."]="รันฮับใหม่เองหลังเกมรีจอย (AFK) ต้องเซฟสคริปต์เป็นไฟล์ตามชื่อด้านล่าง",
    ["Stop all"]="หยุดทุกอย่าง",["Close hub"]="ปิดฮับ",["Save config now"]="บันทึกค่าตอนนี้",
    ["Language changes after the hub is run again."]="ภาษาจะเปลี่ยนหลังรันฮับใหม่",
    ["Auto"]="สวิตช์หลัก",["Game settings"]="ตั้งค่าเกม",
    ["Raid"]="เรด",["Auto Raid"]="ลงเรดอัตโนมัติ",
    ["Makes a raid room by yourself and starts it from Infinite mode. The game's own auto raid then plays raid after raid."]="สร้างห้องเรดคนเดียวแล้วเริ่มจากโหมด Infinite จากนั้นให้ออโต้เรดของเกมเล่นต่อไปเรื่อย ๆ",
    ["Raid boss"]="บอสเรด",["Repeat raids (game's auto raid)"]="เล่นเรดซ้ำ (ออโต้เรดของเกม)",
    ["On: the game starts the next raid by itself. Off: back to Infinite after each raid and the hub starts the next one."]="เปิด: เกมเริ่มเรดถัดไปเอง / ปิด: กลับ Infinite ทุกรอบแล้วฮับเริ่มให้ใหม่",
    ["Element Rush"]="Element Rush",["Auto Element Rush"]="ลง Element Rush อัตโนมัติ",
    ["Fights each element boss while it still has free wins today (3 per boss). Never uses an Elemental Key. Your team for that boss must already be of the right element."]="ตีบอสธาตุแต่ละตัวจนครบสิทธิ์ฟรีวันนี้ (ตัวละ 3 ครั้ง) ไม่ใช้กุญแจธาตุ ทีมของบอสนั้นต้องเป็นธาตุที่ถูกไว้แล้ว",
    ["Bosses (none = all)"]="บอส (ไม่เลือก = ทุกตัว)",
    ["Leave Story / Raid for Element Rush"]="ออกจากเนื้อเรื่อง/เรดไปลง Element Rush",
    ["Team per mode"]="ทีมตามโหมด",
    ["Before the hub starts a mode it switches to this team slot (0 = leave the team as it is). Element Rush uses the game's own team per boss."]="ก่อนเริ่มแต่ละโหมดฮับจะเปลี่ยนเป็นช่องทีมนี้ (0 = ไม่เปลี่ยน) Element Rush ใช้ทีมของบอสที่เกมตั้งไว้",
    ["Team for World Boss"]="ทีมสำหรับ World Boss",["Team for Boss Rush"]="ทีมสำหรับ Boss Rush",["Team for Raid"]="ทีมสำหรับเรด",
    ["Team for Story"]="ทีมสำหรับเนื้อเรื่อง",["Team for Infinite"]="ทีมสำหรับ Infinite",
    ["Rewards"]="รางวัล",["Auto claim rewards"]="เคลมรางวัลอัตโนมัติ",
    ["Claims the daily login reward, finished quests, the quest bonus and milestones when the game shows them ready."]="เคลมรางวัลล็อกอินรายวัน เควสที่เสร็จ โบนัสเควส และ milestone เมื่อเกมขึ้นว่าพร้อม",
    ["Webhook"]="Webhook",["Guild"]="กิลด์",
    ["Auction"]="ประมูล",["Auto auction"]="ประมูลอัตโนมัติ",
    ["Looks for the items you typed and bids the smallest raise the game allows (start price, or +10%), never over your max. Spends gems; your gems are held while you are on top and come back if someone outbids you. Never saved ON."]="หาของตามชื่อที่ใส่ แล้วบิดราคาขั้นต่ำที่เกมยอม (ราคาเริ่ม หรือ +10%) ไม่เกินราคาสูงสุดที่ตั้ง ใช้เพชร เพชรจะถูกกันไว้ตอนเรานำ และคืนถ้ามีคนบิดทับ ไม่จำค่าเปิดข้ามรอบ",
    ["Item"]="ของชิ้นที่ ",[": name contains"]=": ชื่อมีคำว่า",[": max gems"]=": ราคาสูงสุด (เพชร)",["e.g. dragon egg"]="เช่น dragon egg",
    ["Claim auction mail"]="เคลมของในเมลประมูล",
    ["Presses the game's CLAIM ALL in the auction mail when something is waiting: items you won, bids returned, gems from sales, items that came back. Works with Auto auction off too. The mail holds 30; when it is full the game stops bids and sales."]="กด CLAIM ALL ในเมลประมูลให้เมื่อมีของรอ: ของที่ประมูลได้ เพชรที่บิดแล้วโดนทับ เพชรจากการขาย ของที่ขายไม่ออก ใช้ได้แม้ปิดประมูลอัตโนมัติ เมลเก็บได้ 30 ชิ้น ถ้าเต็มเกมจะไม่ให้บิดหรือขาย",
    ["Use BUY NOW when it is at or under my max"]="กดซื้อทันที (BUY NOW) ถ้าราคาไม่เกินที่ตั้ง",
    ["Most gems held in bids at once (0 = no cap)"]="เพชรที่ค้างในการบิดได้สูงสุด (0 = ไม่จำกัด)",
    ["Only bid when it ends within (min, 0 = any time)"]="บิดเฉพาะของที่ใกล้จบภายใน (นาที, 0 = ทุกเวลา)",["Look again every (s)"]="ค้นหาใหม่ทุก (วิ)",
    ["Extra wait between summons (s)"]="รอเพิ่มระหว่างการสุ่ม (วิ)",
    ["The server takes one summon per 1 s (x50: 2 s). This adds time on top, so the game is not flooded with updates."]="เซิร์ฟรับสุ่มได้ 1 ครั้งต่อ 1 วิ (x50: 2 วิ) ค่านี้รอเพิ่มจากนั้น เกมจะได้ไม่อัปเดตถี่จนค้าง",
    ["Best team"]="ทีมที่ดีที่สุด",["Auto best team"]="ใส่ทีมที่ดีที่สุดอัตโนมัติ",
    ["Every minute, works out your strongest team with the game's own power number (team auras included) and puts it on while you are in Infinite mode. Changing the team restarts the wave. It changes the team slot in use."]="ทุก 1 นาที คำนวณทีมที่แรงที่สุดด้วยค่าพลังของเกมเอง (รวมออร่าทีม) แล้วใส่ให้ตอนอยู่โหมด Infinite เปลี่ยนทีมแล้วเกมจะเริ่มเวฟใหม่ และจะแก้ทีมในช่องที่ใช้อยู่",
    ["Swap only when stronger by (%)"]="เปลี่ยนเมื่อแรงกว่าอย่างน้อย (%)",["Put the best team on now"]="ใส่ทีมที่ดีที่สุดตอนนี้",
    ["Raid style"]="รูปแบบเรด",["Solo"]="เล่นคนเดียว",["Host a party"]="สร้างปาร์ตี้",["Join a party"]="เข้าร่วมปาร์ตี้",
    ["Solo = a room just for you. Host = make a party, wait for players, start. Join = join an open party in this server."]="เล่นคนเดียว = ห้องของเราคนเดียว / สร้างปาร์ตี้ = สร้างห้องรอคนเข้าแล้วเริ่ม / เข้าร่วม = เข้าปาร์ตี้ที่เปิดอยู่ในเซิร์ฟนี้",
    ["Host: start when players reach"]="สร้างปาร์ตี้: เริ่มเมื่อคนครบ",["Host: start anyway after (s)"]="สร้างปาร์ตี้: ไม่ครบก็เริ่มหลัง (วิ)",
    ["Join: only parties of my raid boss"]="เข้าร่วม: เฉพาะห้องบอสเดียวกับที่เลือก",["Join: leave if the leader has not started after (s)"]="เข้าร่วม: ออกถ้าหัวห้องไม่เริ่มภายใน (วิ)",
    ["Join: when no party is open"]="เข้าร่วม: ถ้าไม่มีห้องเปิด",["Wait and look again"]="รอแล้วหาใหม่",["Pet vote"]="โหวตเพ็ท",["My pet"]="เพ็ทของเรา",["The leader's pet"]="เพ็ทหัวห้อง",
    ["Knocked out"]="ตอนทีมตาย",["Try again when the team falls"]="ตายแล้วกดเริ่มใหม่",
    ["Presses the game's TRY AGAIN (free restart) when your team is knocked out. Never uses a Revive Token or Robux. In a raid only the leader can restart."]="ทีมตายแล้วกด TRY AGAIN (เริ่มใหม่ฟรี) ของเกมให้ ไม่ใช้ Revive Token หรือ Robux ในเรดเฉพาะหัวห้องที่เริ่มใหม่ได้",
    ["Seconds before pressing"]="รอกี่วิก่อนกด",["Auto guild rewards"]="เคลมรางวัลกิลด์อัตโนมัติ",
    ["Daily check-in, the guild chest, finished guild quests and the guild boss reward, when the game shows them ready."]="เช็คอินรายวัน หีบกิลด์ เควสกิลด์ที่เสร็จ และรางวัลบอสกิลด์ เมื่อเกมขึ้นว่าพร้อม",
    ["Auto guild boss"]="ตีบอสกิลด์อัตโนมัติ",
    ["Fights the guild boss while you have attempts today (from Infinite). Presses TRY AGAIN while attempts are left."]="ตีบอสกิลด์จนหมดสิทธิ์วันนี้ (เริ่มจากโหมด Infinite) กด TRY AGAIN ต่อจนสิทธิ์หมด",
    ["Leave Story / Raid for the guild boss"]="ออกจากเนื้อเรื่อง/เรดไปตีบอสกิลด์",["Team for Guild boss"]="ทีมสำหรับบอสกิลด์",
    ["Open / close key"]="ปุ่มเปิด/ปิดหน้าต่าง",["Stop All & Close"]="หยุดทุกอย่างและปิดฮับ",
    ["Anti-AFK"]="กันหลุด AFK",["Stops the game from kicking you for being idle while the hub plays on its own. Best left on."]="กันเกมเตะเพราะอยู่เฉยๆ ขณะที่ฮับเล่นให้เอง แนะนำให้เปิดไว้",
    ["Event inspector"]="ตัวตรวจ event",["Start recording (120 s)"]="เริ่มบันทึก (120 วิ)",["Stop and save"]="หยุดและบันทึก",
    ["Records only the names of the game's battle events and their fields for 120 s (max 300) into a file. Sends nothing to the game. Use it while you play the mode named in the MD as unknown."]="บันทึกแค่ชื่อ event การต่อสู้และชื่อช่องข้อมูล 120 วิ (สูงสุด 300) ลงไฟล์ ไม่ส่งอะไรให้เกม ใช้ตอนเล่นโหมดที่ MD บอกว่ายังไม่รู้",["Send to Discord"]="ส่งเข้า Discord",
    ["Discord webhook link"]="ลิงก์ Discord webhook",["Ping user ID"]="ไอดีที่จะ ping",
    ["Summon at rarity"]="แจ้งเมื่อสุ่มได้ระดับ",["World Boss result"]="ผล World Boss",["Boss Rush result"]="ผล Boss Rush",
    ["Raid result"]="ผลเรด",["Element Rush result"]="ผล Element Rush",["Send a test"]="ส่งทดสอบ",
    ["The link is kept only in your config file on this computer."]="ลิงก์เก็บไว้ในไฟล์ config ของเครื่องนี้เท่านั้น",
}
-- live status parts (longest first)
local TH_PHRASES={}
local function T(en) if isTH() and TH[en] then return TH[en] end; return en end
local function L(en,th) if isTH() and th then return th end; return en end

-- ===================== game modules (read only) =====================
local G={}
local function req(path)
    local ok,m=pcall(function()
        local o=RS
        for part in string.gmatch(path,"[^%.]+") do
            local nx=o:FindFirstChild(part) or o:WaitForChild(part,5)
            if not nx then error("missing "..path) end
            o=nx
        end
        return require(o)
    end)
    if ok and type(m)=="table" then return m end
    return nil
end
-- v1.2.0: the modules are loaded by the backend after the window is up, each with a time limit (a stuck require no longer
-- holds the window); shared (rules) first, client (live state) after
local MOD_LIST={{"Mail","Shared.Mail"},{"Auction","Shared.Auction"},{"Defs","Shared.Defs"},{"Story","Shared.Story"},{"WB","Shared.WorldBoss"},{"Rush","Shared.BossRush"},{"Raid","Shared.Raid"},
    {"ER","Shared.ElemRush"},{"Elements","Shared.Elements"},{"Meta","Shared.Meta"},
}
-- v1.3.1: the game's Client.* modules are no longer required (the executor may run them a second time, with their loops).
-- Player data comes from the Data event, the mode from Battle "state" events.
R.ModFail={}
function HUB.loadModules(perModule)
    local left=#MOD_LIST
    local status={}
    for i,m in ipairs(MOD_LIST) do
        local st={done=false}; status[i]=st
        task.spawn(function() G[m[1]]=req(m[2]); st.done=true; left=left-1 end)
    end
    local t0=clock()
    while left>0 and clock()-t0<(perModule or 8) do R.Stage=L("loading game modules ","กำลังโหลดโมดูลเกม ")..(#MOD_LIST-left).."/"..#MOD_LIST; task.wait(.1) end
    for i,m in ipairs(MOD_LIST) do
        if not status[i].done then R.ModFail[#R.ModFail+1]=m[2]..L(" (no answer)"," (ไม่ตอบ)")
        elseif G[m[1]]==nil then R.ModFail[#R.ModFail+1]=m[2] end
    end
end
HUB.G=G

local F={}
HUB.F=F
function F.now()
    if G.Defs and type(G.Defs.ServerNow)=="function" then local ok,v=pcall(G.Defs.ServerNow); if ok and tonumber(v) then return tonumber(v) end end
    local ok,v=pcall(function() return workspace:GetServerTimeNow() end)
    if ok and tonumber(v) then return tonumber(v) end
    return os.time()
end
function F.data()
    if G.UI and type(G.UI.Data)=="function" then
        local ok,r=pcall(G.UI.Data)
        if ok and type(r)=="table" and r.gems~=nil then return r end
    end
    return R.Data
end
function F.mmss(s)
    s=math.max(0,math.floor(tonumber(s) or 0))
    local h=math.floor(s/3600); local m=math.floor((s%3600)/60); local x=s%60
    if h>0 then return string.format("%d:%02d:%02d",h,m,x) end
    return string.format("%d:%02d",m,x)
end
function F.fmt(n)
    n=math.floor(tonumber(n) or 0)
    local s=tostring(math.abs(n)); local out=s:reverse():gsub("(%d%d%d)","%1,"):reverse():gsub("^,","")
    return (n<0 and "-" or "")..out
end
function F.charName(key) local c=G.Defs and G.Defs.Chars and G.Defs.Chars[key]; return (type(c)=="table" and c.name) or tostring(key) end
-- 1 Rare, 2 Epic, 3 Legendary, 4 Mythic, 5 Secret, 6 Divine (Defs.RarityOf / IsSecret)
function F.rank(key)
    local c=G.Defs and G.Defs.Chars and G.Defs.Chars[key]
    if type(c)~="table" then return 0 end
    if c.born then return c.divine and 6 or 5 end
    return tonumber(c.rarity) or 1
end
local RANK_OF={Off=nil,Epic=2,Legendary=3,Mythic=4,Secret=5}
local RANK_NAME={"Rare","Epic","Legendary","Mythic","Secret","Divine"}

-- ===================== remotes =====================
function F.remote(name)
    local f=RS:FindFirstChild("Remotes")
    return f and f:FindFirstChild(name) or nil
end
function F.fire(name,...)
    local r=F.remote(name); if not r then return false end
    local a=pack(...)
    local ok=pcall(function() r:FireServer(unpack(a,1,a.n)) end)
    return ok
end
-- one request per kind; result read with F.invokeResult (nil = still waiting)
function F.invoke(kind,name,tag,...)
    local cur=R.Inv[kind]
    if cur and not cur.done then return false,"previous request still waiting" end
    local r=F.remote(name); if not r then return false,name.." not found" end
    local args=pack(...)
    local p={at=clock(),done=false,name=name,tag=tag,seq=R.ModeSeq}
    R.Inv[kind]=p
    task.spawn(function()
        local res=pack(pcall(function() return r:InvokeServer(unpack(args,1,args.n)) end))
        p.ok=res[1]; p.r1=res[2]; p.r2=res[3]; p.done=true
    end)
    return true
end
function F.invokeResult(kind,timeout)
    local p=R.Inv[kind]; if not p then return nil end
    if p.done then R.Inv[kind]=nil; return p end
    if clock()-p.at>(timeout or 20) then R.Inv[kind]=nil; p.timeout=true; return p end
    return nil
end
-- ok, reply-table-or-message
function F.reply(p)
    if p.timeout then return false,L("no reply (unconfirmed)","เกมไม่ตอบ (ยังไม่ยืนยัน)") end
    if not p.ok then return false,tostring(p.r1) end
    if type(p.r1)~="table" then return false,L("empty reply","เกมตอบว่าง") end
    if p.r1.ok==false then return false,tostring(p.r1.msg or L("refused","เกมไม่รับ")) end
    return true,p.r1
end

-- ===================== battle events (read only) =====================
local MODE_TH={inf="โหมด Infinite",story="เนื้อเรื่อง",wb="World Boss",rush="Boss Rush",raid="เรด",duel="ดวล",arena="อารีน่า",dungeon="ดันเจี้ยน",
    erush="Element Rush",gboss="บอสกิลด์",dummy="หุ่นซ้อม",unknown="ยังไม่รู้ (รอข้อมูลจากเกม)",wait="กำลังเข้า..."}
local MODE_EN={inf="Infinite mode",story="Story",wb="World Boss",rush="Boss Rush",raid="Raid",duel="Duel",arena="Arena",dungeon="Dungeon",
    erush="Element Rush",gboss="Guild boss",dummy="DPS dummy",unknown="not known yet (waiting for the game)",wait="joining..."}
function F.modeText(m) m=m or R.Mode; return (isTH() and MODE_TH[m]) or MODE_EN[m] or tostring(m) end
function F.modeOf(p)
    if type(p)~="table" then return nil end
    if p.dg then return "dungeon" end
    if p.erush then return "erush" end
    if p.raid then return "raid" end
    if p.duel then return "duel" end
    if p.arena then return "arena" end
    if p.rush then return "rush" end
    if p.story then return "story" end
    if type(p.gboss)=="table" then
        if p.gboss.world==true then return "wb" end
        if p.gboss.dummy==true then return "dummy" end
        return "gboss"
    end
    if p.gboss then return "gboss" end
    return "inf"
end
function F.setMode(m)
    R.ModeSeq=R.ModeSeq+1
    if m~=R.Mode then R.Mode=m; R.ModeAt=clock() end
end
function F.setFoes(list)
    R.Foes={}
    if type(list)~="table" then return end
    for _,f in ipairs(list) do
        if type(f)=="table" and f.id~=nil and f.side~="team" then
            R.Foes[f.id]={id=f.id,key=f.key,boss=f.boss==true,elite=f.elite==true,alive=f.alive~=false and (tonumber(f.hp) or 1)>0}
        end
    end
    R.Focus.want=nil; R.Focus.tries=0
end
-- event inspector (read only): kind + top-level keys of each Battle event, for the unknowns in the MD
function F.inspRecord(kind,p)
    local I=R.Insp
    if not I.on then return end
    if clock()>I.until_ or #I.list>=300 then I.on=false; F.inspSave(); return end
    local keys={}
    if type(p)=="table" then for k,v in pairs(p) do if #keys<24 then keys[#keys+1]=tostring(k)..":"..type(v)..(type(v)=="table" and ("{"..(function() local s2={} for k2 in pairs(v) do if #s2<12 then s2[#s2+1]=tostring(k2) end end return table.concat(s2,",") end)().."}") or "") end end end
    table.sort(keys)
    I.list[#I.list+1]={t=math.floor((clock()-R.StartAt)*10)/10,kind=tostring(kind),mode=R.Mode,keys=table.concat(keys," ")}
end
function F.inspSave()
    local I=R.Insp
    if type(writefile)~="function" then I.note=L("no writefile","ไม่มี writefile"); return end
    local txt=jenc({place=PLACE_ID,version=VERSION,entries=I.list})
    if txt then pcall(writefile,PRE.."Events.json",txt); I.note=L("saved ","บันทึกแล้ว ")..#I.list..L(" events to "," รายการ ลง ")..PRE.."Events.json" end
end
function F.onBattle(kind,p)
    if R.Insp.on then pcall(F.inspRecord,kind,p) end
    if kind=="state" then
        local m=F.modeOf(p)
        if m then F.setMode(m) end
        R.Results=nil; R.RushWin=nil
        if type(p)=="table" and type(p.foes)=="table" then F.setFoes(p.foes) end
    elseif kind=="wave" then
        local m=F.modeOf(p)
        -- a wave without a mode key does not prove Infinite (other modes may not repeat their key); only a state does
        if m and (m~="inf" or R.Mode=="unknown") then F.setMode(m) end
        if type(p)=="table" and type(p.foes)=="table" then F.setFoes(p.foes) end
    elseif kind=="storyend" then
        if type(p)=="table" then
            R.Results={kind="story",at=clock(),p=p,tries=0}
            if p.win then R.Story.wins=R.Story.wins+1 else R.Story.losses=R.Story.losses+1 end
            R.Story.last=p
        end
    elseif kind=="rushwin" then
        if type(p)=="table" then R.RushWin={at=clock(),p=p} end
    elseif kind=="rushend" then
        if type(p)=="table" then
            R.Results={kind="rush",at=clock(),p=p,tries=0}; R.RushWin=nil
            R.Rush.runs=R.Rush.runs+1
            if p.result=="clear" then R.Rush.clears=R.Rush.clears+1 end
            if S.HookRush then F.hook("Boss Rush",L("result: ","ผล: ")..tostring(p.result or "?")..L(" · runs "," · รอบ ")..R.Rush.runs,0xFFB547) end
        end
    elseif kind=="gbossend" and type(p)=="table" and p.world~=true and p.dummy~=true then
        R.Results={kind="gboss",at=clock(),p=p,tries=0}
        R.Guild.viewAt=-1e9
    elseif kind=="gbossend" then
        if type(p)=="table" and p.world==true then
            R.Results={kind="wb",at=clock(),p=p,tries=0}
            R.WB.dmg=R.WB.dmg+(tonumber(p.total) or 0)
            if S.HookWB then F.hook("World Boss",(p.fell and L("he fell","บอสล้มแล้ว") or L("your team fell","ทีมตาย"))..L(" · damage "," · ดาเมจ ")..F.fmt(p.total)..L(" · left "," · เลือดบอสเหลือ ")..F.fmt(p.left),0xFF5C7A) end
        end
    elseif kind=="raidend" then
        if type(p)=="table" then
            R.Results={kind="raid",at=clock(),p=p,tries=0}
            R.Raid.runs=R.Raid.runs+1
            if p.result=="win" then R.Raid.wins=R.Raid.wins+1 end
            if S.HookRaid then F.hook(L("Raid ","เรด ")..((p.result=="win") and L("cleared","ผ่าน") or L("failed","ไม่ผ่าน")),
                L("runs ","รอบ ")..R.Raid.runs..L(" · wins "," · ชนะ ")..R.Raid.wins,(p.result=="win") and 0x4CF0B0 or 0xFF5C7A) end
        end
    elseif kind=="erushend" then
        if type(p)=="table" then
            R.Results={kind="erush",at=clock(),p=p,tries=0}
            R.ER.runs=R.ER.runs+1
            local win=(p.win==true or p.result=="win")
            if win then R.ER.wins=R.ER.wins+1 end
            if S.HookER then F.hook("Element Rush",L("runs ","รอบ ")..R.ER.runs..L(" · wins "," · ชนะ ")..R.ER.wins,0x59C8FF) end
        end
    elseif kind=="rvoffer" then
        if type(p)=="table" then
            if p.op=="offer" then R.Revive={at=clock(),p=p,tries=0}
            elseif p.op=="done" or p.op=="close" then R.Revive=nil end
        end
    elseif kind=="worldboss" then
        R.WB.viewAt=-1e9
    elseif kind=="target" then
        R.Focus.cur=(type(p)=="table" and p.id) or nil
    elseif kind=="die" then
        if type(p)=="table" and R.Foes[p.id] then R.Foes[p.id].alive=false end
    end
end
function F.guessMode()
    local function on(mod,fn) if mod and type(mod[fn])=="function" then local ok,v=pcall(mod[fn]); return ok and v==true end; return false end
    if on(G.StoryUI,"InStory") then return "story" end
    if on(G.RushUI,"InRush") then return "rush" end
    if G.ERUI and on(G.ERUI,"InFight") then return "erush" end
    if on(G.RaidUI,"InRaid") then return "raid" end
    if on(G.DuelUI,"InDuel") then return "duel" end
    if on(G.GuildUI,"InFight") then return "gboss" end
    return nil
end

-- ===================== World Boss / Boss Rush / Story: one controller =====================
-- Every mode change (fight / again / quit / start / continue / leave) goes through the single kind "mode",
-- so two systems never send at the same time.
function F.wbUp(now) if not G.WB then return false end; local ok,v=pcall(G.WB.Up,now); return ok and v==true end
function F.wbDead(now)
    local v=R.WB.view
    if type(v)~="table" or not v.dead then return false end
    local ok,e=pcall(G.WB.Epoch,now)
    return ok and v.e==e
end
function F.rushRest(d,now)
    if not G.Rush or type(d)~="table" then return 0 end
    local ok,v=pcall(G.Rush.RestLeft,d.rushClearAt,now)
    return ok and tonumber(v) or 0
end
function F.wbEpoch(now) if not G.WB then return nil end; local ok,e=pcall(G.WB.Epoch,now); if ok then return e end; return nil end
local RANK={wb=1,rush=2,gboss=3,erush=4,raid=5,story=6}
function F.erPick(d)
    local E=G.ER
    if not E or type(d)~="table" then return nil end
    local list=(#S.ERBosses>0) and S.ERBosses or E.List or {}
    local c=clock()
    for _,k in ipairs(list) do
        if not (R.ER.skip[k] and c<R.ER.skip[k]) then
            local okW,left=pcall(E.WinsLeft,d,k,d.day)
            if okW and tonumber(left) and left>0 then
                local okT,team=pcall(E.TeamOf,d,k)
                local okK,good=pcall(E.TeamOk,d,k,G.Elements,okT and team or nil)
                if okK and good then return k end
            end
        end
    end
    return nil
end
function F.want(now)
    local c=clock(); local d=F.data()
    if S.AutoWB and G.WB and F.wbUp(now) and not F.wbDead(now) and c>=R.WB.waitUntil and (R.WB.skipEpoch==nil or R.WB.skipEpoch~=F.wbEpoch(now)) then return "wb" end
    if S.AutoRush and G.Rush and d and F.rushRest(d,now)<=0 and c>=R.Rush.waitUntil then return "rush" end
    if S.AutoGBoss and c>=R.Guild.waitUntil and F.gbTries()>0 then return "gboss" end
    if S.AutoER and G.ER and d and c>=R.ER.waitUntil and F.erPick(d) then return "erush" end
    if S.AutoRaid and G.Raid and d and c>=R.Raid.waitUntil then return "raid" end
    if S.AutoStory and G.Story and d and c>=R.Story.waitUntil then return "story" end
    return nil
end
-- may the hub leave the endless mode m (story / raid) for the wanted mode w?
function F.leaveFor(w,m)
    if not w or not RANK[w] or not RANK[m] or RANK[w]>=RANK[m] then return false end
    if w=="wb" then return S.WBLeaveStory==true end
    if w=="rush" then return S.RushLeaveStory==true end
    if w=="erush" then return S.ERLeave==true end
    if w=="gboss" then return S.GBLeave==true end
    return false
end
-- party (raid room) state: the game's Party event, or a stand-in right after our own create / join until that event comes
function F.party()
    local P=R.Party
    if type(P)=="table" and P.state~="fight" then return P end
    local c=clock()
    if R.Raid.hostAt and c-R.Raid.hostAt<S.PartyWait+15 then return {state="lobby",leader=UID,members={{id=UID}},stand=true} end
    if R.Raid.joinedAt and c-R.Raid.joinedAt<S.JoinWait+15 then return {state="lobby",leader=-1,members={},stand=true} end
    return nil
end
function F.partyLeader(P) return P and P.leader==UID end
local TEAM_KEY={gboss="TeamGBoss",wb="TeamWB",rush="TeamRush",raid="TeamRaid",story="TeamStory",inf="TeamInf"}
function F.teamSlot(d)
    if R.Team.kept then return R.Team.kept end
    return tonumber(type(d)=="table" and d.teamSlot) or 1
end
-- true = the wanted team slot is in use (or we waited 3 s for it); sends TeamSlot like the game's team buttons (window closed)
function F.teamReady(slot,d)
    local T=R.Team; local c=clock()
    if not slot or slot<=0 then return true end
    if F.teamSlot(d)==slot then T.want=nil; return true end
    if T.want~=slot or c-T.at>60 then
        T.want=slot; T.at=c
        F.fire("TeamSlot",slot)
        T.note=L("switching to team ","กำลังเปลี่ยนเป็นทีม ")..slot
        return false
    end
    if c-T.at<3 then return false end
    T.note=L("team ","ทีม ")..slot..L(" not confirmed by the game, going on"," เกมยังไม่ยืนยัน ไปต่อเลย")
    return true
end
function F.storyPick(d)
    local St=G.Story
    if not St or type(d)~="table" then return nil,nil,L("no story data yet","ยังไม่มีข้อมูลเนื้อเรื่อง") end
    if S.StoryPick=="Stage" then
        local a,b=string.match(S.StoryStage or "","^%s*(%d+)%s*%-%s*(%d+)%s*$")
        a=tonumber(a); b=tonumber(b)
        local per=tonumber(St.PerChapter) or 10
        if not a or not b or b<1 or b>per or a<1 then return nil,nil,L("stage code must look like 3-5","รหัสด่านต้องเป็นแบบ 3-5") end
        local n=(a-1)*per+b
        local diff=S.StoryDiff
        if not St.Stage(n) then return nil,nil,L("no such stage","ไม่มีด่านนี้") end
        if not St.DiffUnlocked(d,diff) then return nil,nil,L("that difficulty is locked","ความยากนี้ยังไม่ปลดล็อก") end
        if not St.Unlocked(St.Prog(d,diff),n) then return nil,nil,L("that stage is locked","ด่านนี้ยังไม่ปลดล็อก") end
        return diff,n
    end
    local ok,diff,n=pcall(St.Continue,d)
    if not ok or not n then return nil,nil,L("could not read the next stage","อ่านด่านถัดไปไม่ได้") end
    return diff,n
end
function F.stageText(n,diff)
    local St=G.Story; if not St then return tostring(n) end
    local st=St.Stage(n); local code=st and st.code or tostring(n)
    local dd=St.Diffs and St.Diffs[tonumber(diff) or 1]
    if dd and (tonumber(diff) or 1)>1 then return tostring(dd.name).." "..code end
    return code
end
local STORY_AUTO={Next=true,Repeat="repeat",Off=false}
function F.send(tag,remote,...)
    local ok,why=F.invoke("mode",remote,tag,...)
    if ok then R.LastAct=tag else R.LastError=tostring(why) end
    return ok
end
function F.start(w,d)
    local c=clock()
    if not F.teamReady(S[TEAM_KEY[w] or ""],d) then return end
    if w=="wb" then
        if F.send("wbfight","WorldBoss","fight") then R.WB.note=L("joining the World Boss","กำลังเข้า World Boss") end
    elseif w=="rush" then
        if F.send("rushstart","Rush","start",S.RushId) then R.Rush.note=L("starting the rush","กำลังเริ่ม Rush") end
    elseif w=="gboss" then
        if F.send("gbstart","Guild","bossstart") then R.Guild.note=L("starting the guild boss","กำลังเริ่มบอสกิลด์") end
    elseif w=="erush" then
        local k=F.erPick(d)
        if not k then R.ER.waitUntil=c+30; return end
        R.ER.cur=k
        if F.send("erstart","Elem","start",k) then R.ER.note=L("starting ","กำลังเริ่ม ")..F.erName(k) end
    elseif w=="raid" then
        if d.raidAuto~=(S.RaidRepeat==true) then F.fire("Setting","raidAuto",S.RaidRepeat==true) end
        local style=S.RaidStyle
        if style=="Join" and R.Raid.joinFallback then style=R.Raid.joinFallback end
        if style=="Join" then
            local id=R.Raid.joinId
            if id then
                R.Raid.joinId=nil
                if F.send("raidjoin","Raid","join",id) then R.Raid.joinTry=id; R.Raid.note=L("joining a party","กำลังเข้าปาร์ตี้") end
            elseif F.send("raidlist","Raid","list") then R.Raid.note=L("looking for open parties","กำลังหาปาร์ตี้ที่เปิดอยู่") end
            return
        end
        R.Raid.creating=style
        if F.send("raidcreate","Raid","create",S.RaidDiff,S.RaidBoss) then R.Raid.note=(style=="Host") and L("making a party","กำลังสร้างปาร์ตี้") or L("making a raid room","กำลังสร้างห้องเรด") end
    elseif w=="story" then
        local diff,n,why=F.storyPick(d)
        if not n then R.Story.note=tostring(why); R.Story.waitUntil=c+15; return end
        local want=STORY_AUTO[S.StoryAfter]
        if d.storyAuto~=want then F.fire("Setting","storyAuto",want) end
        if F.send("storystart","Story","start",n,diff) then R.Story.note=L("starting ","กำลังเริ่มด่าน ")..F.stageText(n,diff) end
    end
end
function F.erName(k) local E=G.ER; local b=E and E.Bosses and E.Bosses[k]; return (b and b.name) or tostring(k) end
-- after an accepted start: "joining" for 10 s, unless the game already sent the new state while we waited for the reply
function F.waitState(p)
    if R.ModeSeq==p.seq then R.Mode="wait"; R.WaitUntil=clock()+10 end
end
function F.modeReply(p)
    local c=clock(); local ok,r=F.reply(p); local tag=p.tag
    local fail=not ok and tostring(r) or nil
    if tag=="wbfight" or tag=="wbagain" then
        if ok then R.WB.fights=R.WB.fights+1; R.WB.note=L("fighting the World Boss","กำลังตี World Boss"); F.waitState(p); R.Results=nil
        else R.WB.note=L("not joined: ","เข้าไม่ได้: ")..fail; R.WB.waitUntil=c+30; R.WB.viewAt=-1e9; if R.Results then R.Results.sentAt=c end end
    elseif tag=="wbquit" then
        if ok then R.Results=nil; F.waitState(p); R.WB.note=L("back from the World Boss","ออกจาก World Boss แล้ว")
        else R.WB.note=L("quit refused: ","ออกไม่ได้: ")..fail end
    elseif tag=="rushstart" then
        if ok then R.Rush.note=L("in the rush","อยู่ใน Rush"); F.waitState(p)
        else R.Rush.note=L("not started: ","เริ่มไม่ได้: ")..fail; R.Rush.waitUntil=c+60 end
    elseif tag=="rushcont" or tag=="rushquit" then
        if ok then R.Rush.note=(tag=="rushcont") and L("continue pressed","กด CONTINUE แล้ว") or L("quit & bank pressed","กด QUIT & BANK แล้ว")
        else R.Rush.note=L("choice refused: ","เลือกไม่ได้: ")..fail end
    elseif tag=="rushleave" then
        if ok then R.Results=nil; F.waitState(p); R.Rush.note=L("rush over","จบ Rush แล้ว")
        else R.Rush.note=L("leave refused: ","ออกไม่ได้: ")..fail end
    elseif tag=="storystart" then
        if ok then F.waitState(p); R.Story.note=L("in the stage","อยู่ในด่าน")
        else R.Story.note=L("not started: ","เริ่มไม่ได้: ")..fail; R.Story.waitUntil=c+20 end
    elseif tag=="storyleave" then
        if ok then R.Results=nil; F.waitState(p); R.LeaveSince=nil; R.Story.note=L("left the stage","ออกจากด่านแล้ว")
        else R.Story.note=L("leave refused: ","ออกไม่ได้: ")..fail end
    elseif tag=="gbstart" or tag=="gbagain" then
        if ok then R.Guild.fights=R.Guild.fights+1; F.waitState(p); R.Results=nil; R.Guild.note=L("fighting the guild boss","กำลังตีบอสกิลด์")
        else R.Guild.note=L("not started: ","เริ่มไม่ได้: ")..fail; R.Guild.waitUntil=c+300; R.Guild.viewAt=-1e9 end
    elseif tag=="gbquit" then
        if ok then R.Results=nil; F.waitState(p); R.Guild.viewAt=-1e9; R.Guild.note=L("guild boss done","จบบอสกิลด์แล้ว")
        else R.Guild.note=L("quit refused: ","ออกไม่ได้: ")..fail end
    elseif tag=="erstart" then
        if ok then F.waitState(p); R.ER.note=L("fighting ","กำลังตี ")..F.erName(R.ER.cur)
        else R.ER.note=L("not started: ","เริ่มไม่ได้: ")..fail; if R.ER.cur then R.ER.skip[R.ER.cur]=c+600 end end
    elseif tag=="erleave" then
        if ok then R.Results=nil; F.waitState(p); R.ER.note=L("back from Element Rush","ออกจาก Element Rush แล้ว")
        else R.ER.note=L("leave refused: ","ออกไม่ได้: ")..fail end
    elseif tag=="raidlist" then
        if ok then
            local best=nil
            for _,pt in ipairs(type(r.parties)=="table" and r.parties or {}) do
                if type(pt)=="table" and pt.id~=nil and (tonumber(pt.n) or 0)<4 and not (R.Raid.skip[pt.id] and c<R.Raid.skip[pt.id])
                    and (not S.JoinBoss or pt.boss==nil or pt.boss==S.RaidBoss) then
                    if not best or (tonumber(pt.n) or 0)>(tonumber(best.n) or 0) then best=pt end
                end
            end
            if best then R.Raid.joinId=best.id; R.Raid.note=L("party found: ","เจอปาร์ตี้: ")..tostring(best.n or "?").."/4"
            else
                R.Raid.note=L("no open party","ไม่มีปาร์ตี้เปิดอยู่")
                if S.JoinFallback~="Wait" then R.Raid.joinFallback=S.JoinFallback; R.Raid.note=R.Raid.note..L(" - making my own"," - สร้างเอง")
                else R.Raid.waitUntil=c+15 end
            end
        else R.Raid.note=L("party list: ","อ่านรายการปาร์ตี้ไม่ได้: ")..fail; R.Raid.waitUntil=c+30 end
    elseif tag=="raidjoin" then
        if ok then R.Raid.joinedAt=c; R.Raid.note=L("in a party, waiting for the leader","อยู่ในปาร์ตี้ รอหัวห้องเริ่ม")
        else R.Raid.note=L("join refused: ","เข้าไม่ได้: ")..fail; if R.Raid.joinTry then R.Raid.skip[R.Raid.joinTry]=c+120 end end
    elseif tag=="partyvote" then
        R.Raid.note=ok and L("pet vote sent","โหวตเพ็ทแล้ว") or (L("vote refused: ","โหวตไม่ได้: ")..fail)
    elseif tag=="raidcreate" and R.Raid.creating=="Host" then
        if ok then R.Raid.hostAt=c; R.Raid.fails=0; R.Raid.joinFallback=nil; R.Raid.note=L("party made, waiting for players","สร้างปาร์ตี้แล้ว รอคนเข้า")
        else
            R.Raid.note=L("party not made: ","สร้างปาร์ตี้ไม่ได้: ")..fail; R.Raid.fails=R.Raid.fails+1; R.Raid.needLeave=true
            R.Raid.waitUntil=c+((R.Raid.fails>=2) and 60 or 5)
        end
    elseif tag=="raidcreate" then
        if ok then R.Raid.lobby=true; R.Raid.fails=0; R.Raid.joinFallback=nil; R.Raid.note=L("raid room made, starting","สร้างห้องแล้ว กำลังเริ่ม")
        else
            R.Raid.note=L("room not made: ","สร้างห้องไม่ได้: ")..fail; R.Raid.fails=R.Raid.fails+1; R.Raid.needLeave=true
            R.Raid.waitUntil=c+((R.Raid.fails>=2) and 60 or 5)
        end
    elseif tag=="raidstart" then
        R.Raid.lobby=false; R.Raid.hostAt=nil
        if ok then F.waitState(p); R.Raid.note=L("in the raid","อยู่ในเรด")
        else R.Raid.note=L("not started: ","เริ่มไม่ได้: ")..fail; R.Raid.needLeave=true; R.Raid.waitUntil=c+30 end
    elseif tag=="raidleave" or tag=="raidback" then
        if tag=="raidleave" and ok then R.Party=nil; R.Raid.hostAt=nil; R.Raid.joinedAt=nil end
        if ok then R.Results=nil; R.LeaveSince=nil; if tag=="raidback" or R.Mode=="raid" then F.waitState(p) end; R.Raid.note=L("left the raid","ออกจากเรดแล้ว")
        else R.Raid.note=L("leave refused: ","ออกไม่ได้: ")..fail end
    end
    if fail then R.LastError=tag..": "..fail; R.ModeNext=c+3 end
end
-- result screens: send once, again after 10 s if still there (3 tries)
function F.resultSend(res,tag,remote,...)
    local c=clock()
    if res.sentAt and c-res.sentAt<10 then return end
    if res.tries>=3 then R.Results=nil; return end
    res.tries=res.tries+1; res.sentAt=c
    F.send(tag,remote,...)
end
function F.modeTick()
    local c=clock(); local now=F.now()
    local p=F.invokeResult("mode",15)
    if p then F.modeReply(p); return end
    if R.Inv.mode then return end
    if c<R.ModeNext then return end
    if R.Mode=="wait" and c>R.WaitUntil then R.Mode=F.guessMode() or "unknown"; R.ModeAt=c end
    -- Boss Rush: the choice between beasts
    local rw=R.RushWin
    if rw and S.AutoRush then
        if c-rw.at<S.RushDelay then return end
        local idx=tonumber(rw.p.idx) or 0
        local bank=S.RushBank>0 and idx>=S.RushBank
        R.RushWin=nil
        F.send(bank and "rushquit" or "rushcont","Rush",bank and "quit" or "continue")
        return
    end
    -- raid room: start right after it is made; leave a room that could not start
    if R.Raid.lobby then F.send("raidstart","Raid","start"); return end
    if R.Raid.needLeave then R.Raid.needLeave=false; F.send("raidleave","Raid","leave"); return end
    -- a party room (host / join): vote, start as leader, leave when waited too long or a higher mode wants you
    local P=(S.AutoRaid or R.Raid.hostAt or R.Raid.joinedAt) and F.party() or nil
    if P then
        local w=F.want(now)
        if F.leaveFor(w,"raid") then F.send("raidleave","Raid","leave"); return end
        if P.state=="vote" then
            local key=tostring(P.voteT or P.voteLeft or "v")
            if R.Raid.voted~=key then
                local pickOwner=nil
                for _,cd in ipairs(type(P.cands)=="table" and P.cands or {}) do
                    if type(cd)=="table" then
                        if S.PartyVote=="Mine" and cd.owner==UID then pickOwner=cd.owner end
                        if pickOwner==nil and cd.owner==P.leader then pickOwner=cd.owner end
                    end
                end
                if pickOwner==nil and type(P.cands)=="table" and type(P.cands[1])=="table" then pickOwner=P.cands[1].owner end
                R.Raid.voted=key
                if pickOwner~=nil then F.send("partyvote","Raid","vote",pickOwner) end
            end
            return
        end
        if P.state=="lobby" then
            local n=type(P.members)=="table" and #P.members or 1
            if F.partyLeader(P) then
                local since=R.Raid.hostAt or R.Raid.lobbySeen or c
                R.Raid.lobbySeen=R.Raid.lobbySeen or c
                R.Raid.note=L("party ","ปาร์ตี้ ")..n.."/4"..L(" · starting at "," · เริ่มเมื่อครบ ")..S.PartyMin..L(" or in "," หรืออีก ")..math.max(0,math.ceil(S.PartyWait-(c-since))).."s"
                if n>=S.PartyMin or c-since>=S.PartyWait then R.Raid.lobbySeen=nil; F.send("raidstart","Raid","start") end
            else
                local since=R.Raid.joinedAt or R.Raid.lobbySeen or c
                R.Raid.lobbySeen=R.Raid.lobbySeen or c
                if c-since>=S.JoinWait then
                    R.Raid.lobbySeen=nil
                    if P.id~=nil then R.Raid.skip[P.id]=c+300 end
                    R.Raid.note=L("leader did not start, leaving","หัวห้องไม่เริ่ม ออกไปหาห้องใหม่"); F.send("raidleave","Raid","leave")
                end
            end
            return
        end
    else
        R.Raid.lobbySeen=nil
    end
    -- result screens
    local res=R.Results
    if res then
        if c-res.at<1 then return end
        if c-res.at>90 then R.Results=nil; return end
        if res.kind=="wb" then
            if not S.AutoWB or c-res.at<S.WBDelay then return end
            local again=S.WBAgain and res.p.alive==true and F.wbUp(now)
            if not again and (not S.WBAgain or res.p.alive~=true) then R.WB.skipEpoch=F.wbEpoch(now) end
            if again then F.resultSend(res,"wbagain","WorldBoss","again") else F.resultSend(res,"wbquit","WorldBoss","quit") end
        elseif res.kind=="rush" then
            if not S.AutoRush or c-res.at<S.RushDelay then return end
            F.resultSend(res,"rushleave","Rush","leave")
        elseif res.kind=="gboss" then
            if not S.AutoGBoss or c-res.at<S.GBDelay then return end
            local tries=tonumber(res.p.tries)
            local again=tries~=nil and tries>0 and not ((res.p.fell or res.p.result=="win") and res.p.next==nil)
            if again then F.resultSend(res,"gbagain","Guild","bossagain") else F.resultSend(res,"gbquit","Guild","bossquit") end
        elseif res.kind=="erush" then
            if not S.AutoER or c-res.at<S.ERDelay then return end
            F.resultSend(res,"erleave","Elem","leave")
        elseif res.kind=="raid" then
            local w=F.want(now)
            local queued=res.p.autoIn~=nil and S.RaidRepeat
            if F.leaveFor(w,"raid") or (S.AutoRaid and not queued) then
                if c-res.at>=S.RaidDelay then F.resultSend(res,"raidback","Raid","back") end
            end
        elseif res.kind=="story" then
            local w=F.want(now)
            local queued=res.p.autoNext~=nil and res.p.autoNext~=0 and res.p.autoNext~=false
            if F.leaveFor(w,"story") then F.resultSend(res,"storyleave","Story","leave")
            elseif S.AutoStory and not queued and c-res.at>=2 then F.resultSend(res,"storyleave","Story","leave") end
        end
        return
    end
    -- starts
    local w=F.want(now)
    local m=R.Mode
    local idle=(m=="inf") or (m=="unknown" and c-R.StartAt>8)
    if idle and w then F.start(w,F.data()); return end
    if idle and S.TeamInf>0 then F.teamReady(S.TeamInf,F.data()) end
    if (m=="story" or m=="raid") and F.leaveFor(w,m) then
        R.LeaveSince=R.LeaveSince or c
        if c-R.LeaveSince>=S.StoryLeaveWait then
            R.LeaveSince=nil
            if m=="story" then F.send("storyleave","Story","leave") else F.send("raidleave","Raid","leave") end
        end
    else
        R.LeaveSince=nil
    end
end
-- World Boss view (read only): every 30 s while Auto World Boss is on and he is up
function F.wbViewTick()
    if not S.AutoWB or not G.WB then return end
    local p=F.invokeResult("wbview",15)
    if p then
        local ok,r=F.reply(p)
        if ok then R.WB.view=r end
        return
    end
    if R.Inv.wbview then return end
    local c=clock()
    if c-R.WB.viewAt<30 or not F.wbUp(F.now()) then return end
    R.WB.viewAt=c
    F.invoke("wbview","WorldBoss","view","view")
end
-- loot bags: one at a time, the next once the data shows the bag gone (at most 3 s)
function F.bagTick()
    local B=R.Bags
    local p=F.invokeResult("bag",15)
    if p then
        local ok,r=F.reply(p)
        if ok then B.n=B.n+1; B.note=L("opened ","เปิดแล้ว ")..B.n
        else B.note=tostring(r); B.next=clock()+60 end
        return
    end
    if not S.WBBags or R.Inv.bag then return end
    local c=clock()
    if c<B.next then return end
    local d=F.data(); local have=d and tonumber(d.wbBags) or 0
    if have<=0 then B.prev=nil; return end
    if B.prev and have>=B.prev and c-B.sentAt<3 then return end
    B.prev=have; B.sentAt=c; B.next=c+.3
    F.invoke("bag","WorldBoss","openbag","openbag")
end
-- focus the boss: the same Target event the game sends when you tap an enemy; again every 1.5 s (3 times) until the game confirms
function F.focusTick()
    local Fo=R.Focus
    if not S.FocusBoss and not S.FocusElite then return end
    local best=nil
    for _,f in pairs(R.Foes) do
        if f.alive and ((S.FocusBoss and f.boss) or (S.FocusElite and f.elite)) then
            if not best or (f.boss and not best.boss) then best=f end
        end
    end
    if not best then Fo.note=L("no boss in this wave","เวฟนี้ไม่มีบอส"); return end
    if Fo.cur==best.id then Fo.note=L("team on ","ทีมกำลังตี ")..F.charName(best.key); return end
    local c=clock()
    if Fo.want~=best.id then Fo.want=best.id; Fo.tries=0; Fo.at=-1e9 end
    if Fo.tries>=3 or c-Fo.at<1.5 then return end
    Fo.at=c; Fo.tries=Fo.tries+1
    if F.fire("Target",best.id) then Fo.sent=Fo.sent+1; Fo.note=L("tapping ","กำลังแตะ ")..F.charName(best.key) end
end

-- ===================== fast summon =====================
function F.featured()
    if G.BannerUI and type(G.BannerUI.FeaturedNow)=="function" then
        local ok,k=pcall(G.BannerUI.FeaturedNow); if ok and type(k)=="string" then return k end
    end
    local k=RS:GetAttribute("FeaturedMythic")
    if type(k)=="string" and G.Defs and G.Defs.Chars and G.Defs.Chars[k] then return k end
    local pool=G.Defs and G.Defs.FeaturedPool
    return pool and pool.keys and pool.keys[1] or nil
end
function F.bannerLive(id)
    if id=="" then return true end
    local b=G.Defs and G.Defs.BannerById and G.Defs.BannerById[id]
    if not b then return false end
    local ok,v=pcall(G.Defs.BannerLive,b,F.now())
    return ok and v==true
end
function F.liveBanners()
    local out={}
    pcall(function()
        for _,b in ipairs((G.Defs and G.Defs.Banners) or {}) do
            local ok,v=pcall(G.Defs.BannerLive,b,F.now())
            if ok and v and type(b)=="table" and b.id then out[#out+1]=b end
        end
    end)
    return out
end
function F.sumCost(d,count)
    if not G.Defs then return math.huge end
    local tier=nil
    if S.SumTier~="normal" then local ok,t=pcall(G.Defs.Tier,S.SumTier); if ok then tier=t end end
    local ok,v=pcall(G.Defs.SummonCost,d,count,nil,tier)
    return ok and tonumber(v) or math.huge
end
function F.sumWait(count)
    if G.Defs and type(G.Defs.SummonWait)=="function" then local ok,v=pcall(G.Defs.SummonWait,count); if ok and tonumber(v) then return tonumber(v) end end
    return count==50 and 2 or 1
end
function F.sumStop(why)
    local M=R.Sum
    if not M.on and not S.AutoSummon then return end
    M.on=false; S.AutoSummon=false; M.lastStop=why
    M.note=L("stopped: ","หยุดแล้ว: ")..why
    if HUB.UI and HUB.UI.SumToggle then R.Hydrating=true; pcall(function() HUB.UI.SumToggle:Set(false) end); task.delay(.1,function() R.Hydrating=false end) end
    if HUB.notify then HUB.notify(L("Fast summon","สุ่มไว"),M.note) end
end
function F.sumResults(list)
    local M=R.Sum
    local stopRank=RANK_OF[S.SumStopAt]
    local want={}
    for _,k in ipairs(S.SumStopChars) do want[k]=true end
    local hit=nil
    for _,v in ipairs(type(list)=="table" and list or {}) do
        local key=type(v)=="table" and v.key or nil
        if key then
            M.pulled=M.pulled+1
            local rk=F.rank(key)
            M.got[rk]=(M.got[rk] or 0)+1
            if not hit and ((stopRank and rk>=stopRank) or want[key]) then hit=key end
            local hr=RANK_OF[S.HookSumAt]
            if hr and rk>=hr then F.hook(L("Summon: ","สุ่มได้: ")..F.charName(key),tostring(RANK_NAME[rk] or "?"),rk>=5 and 0xB99AFF or 0xFF466E) end
        end
    end
    return hit
end
function F.sumTick()
    local M=R.Sum
    local p=F.invokeResult("roll",20)
    if p then
        if p.tag=="free" then
            local ok,r=F.reply(p)
            if ok then F.sumResults(r.results); M.note=L("free summon done","สุ่มฟรีแล้ว") else M.note=L("free summon: ","สุ่มฟรี: ")..tostring(r) end
            return
        end
        if p.timeout then F.sumStop(L("no reply in 20 s (unconfirmed, not sent again)","เกมไม่ตอบใน 20 วิ (ยังไม่ยืนยัน ไม่ส่งซ้ำ)")); return end
        if not p.ok then F.sumStop(L("error: ","ผิดพลาด: ")..tostring(p.r1)); return end
        local r=p.r1
        if type(r)~="table" then F.sumStop(L("empty reply","เกมตอบว่าง")); return end
        if not r.ok then
            local msg=tostring(r.msg or "")
            if string.find(string.lower(msg),"too fast",1,true) and M.tooFast<5 then
                M.tooFast=M.tooFast+1; M.next=clock()+F.sumWait(S.SumCount)*.5+.2; return
            end
            F.sumStop(msg~="" and msg or L("the game refused","เกมไม่รับ")); return
        end
        M.tooFast=0; M.n=M.n+1
        if M.gemsAtSend then M.checkGems=M.gemsAtSend; M.checkAt=clock() end
        local hit=F.sumResults(r.results)
        M.note=L("request ","ครั้งที่ ")..M.n..L(" done"," สำเร็จ")
        if hit then F.sumStop(L("got ","ได้ ")..F.charName(hit).." ("..tostring(RANK_NAME[F.rank(hit)] or "?")..")"); return end
        if S.SumMax>0 and M.n>=S.SumMax then F.sumStop(L("reached the request limit","ครบจำนวนครั้งที่ตั้งไว้")); return end
        return
    end
    if not S.AutoSummon then M.on=false; return end
    if R.Inv.roll then return end
    local c=clock()
    if c<M.next then return end
    if c<(R.LagUntil or 0) then M.note=L("the game is lagging, summon paused","เกมแลคอยู่ พักการสุ่มไว้ก่อน"); return end
    local d=F.data()
    if type(d)~="table" then M.note=L("waiting for game data","รอข้อมูลจากเกม"); return end
    if not G.Defs then F.sumStop(L("game modules not readable","อ่านโมดูลเกมไม่ได้")); return end
    -- v1.4.1: the next summon only after the game's data shows the gems of the last one spent (at most 3 s)
    if M.checkGems then
        local now_g=tonumber(d.gems) or 0
        if now_g<M.checkGems then M.checkGems=nil; M.noDrop=0
        elseif c-M.checkAt<3 then M.note=L("waiting for the game to show the result","รอเกมอัปเดตผลการสุ่ม"); return
        else
            M.checkGems=nil; M.noDrop=(M.noDrop or 0)+1
            if M.noDrop>=2 then F.sumStop(L("the game's gems did not change after 2 summons (unconfirmed) - stopped to be safe","เพชรในเกมไม่เปลี่ยนหลังสุ่ม 2 ครั้ง (ยังไม่ยืนยัน) หยุดไว้ก่อนเพื่อความปลอดภัย")); return end
        end
    end
    local count=S.SumCount
    local cost=F.sumCost(d,count)
    local gems=tonumber(d.gems) or 0
    if gems-cost<S.SumKeep or cost==math.huge then F.sumStop(L("not enough gems (keep ","เพชรไม่พอ (เก็บไว้ ")..F.fmt(S.SumKeep)..")"); return end
    if not F.bannerLive(S.SumBanner) then F.sumStop(L("this banner has ended","ตู้นี้หมดเวลาแล้ว")); return end
    M.on=true
    local banner=S.SumBanner~="" and S.SumBanner or nil
    local featured=nil
    if banner==nil then featured=F.featured() end
    M.next=c+F.sumWait(count)+.12+S.SumGap
    M.gemsAtSend=gems
    F.invoke("roll","Roll","pull",count,banner,nil,featured,S.SumTier)
end
function F.freeSummon()
    local d=F.data()
    if type(d)~="table" or not G.Defs then return L("no game data yet","ยังไม่มีข้อมูลเกม") end
    local ok,left=pcall(G.Defs.FreeLeft,d,F.now())
    if ok and tonumber(left) and left>0 then return L("next free summon in ","สุ่มฟรีครั้งถัดไปอีก ")..F.mmss(left) end
    if R.Inv.roll then return L("a summon is still waiting","ยังมีคำขอสุ่มรออยู่") end
    F.invoke("roll","Roll","free",10,nil,"free",F.featured(),nil)
    return L("free summon sent","ส่งสุ่มฟรีแล้ว")
end

-- ===================== rewards: daily login, quests, milestones (Meta.Claimable, the game's red dots) =====================
function F.claimTick()
    local Cl=R.Claim; local c=clock()
    local p=F.invokeResult("claim",15)
    if p then
        local ok,r=F.reply(p)
        if ok then Cl.n=Cl.n+1; Cl.note=L("claimed: ","เคลมแล้ว: ")..tostring(p.tag)
        else Cl.note=tostring(p.tag)..": "..tostring(r); Cl.cool[p.tag]=c+300 end
        Cl.next=c+1.5
        return
    end
    if not S.AutoClaim or R.Inv.claim or c<Cl.next or not G.Meta then return end
    local d=F.data(); if type(d)~="table" then return end
    local ok,cl=pcall(G.Meta.Claimable,d)
    if not ok or type(cl)~="table" then Cl.next=c+30; return end
    local function free(tag) return not Cl.cool[tag] or c>=Cl.cool[tag] end
    if cl.daily and free("daily") then F.invoke("claim","Claim","daily","daily"); return end
    if (cl.missions or cl.milestones or cl.index) and free("all") then F.invoke("claim","Claim","all","all"); Cl.cool.all=c+20; return end
    if cl.missions and free("bonus") then F.invoke("claim","Claim","bonus","bonus"); Cl.cool.bonus=c+60; return end
    if cl.milestones or cl.index then
        for _,m in ipairs(G.Meta.Milestones or {}) do
            local tag="ms:"..tostring(m.id)
            if not (d.ms and d.ms[m.id]) and free(tag) then
                local okP,prog=pcall(G.Meta.MilestoneProgress,d,m)
                if okP and tonumber(prog) and prog>=(m.goal or math.huge) then
                    F.invoke("claim","Claim",tag,"milestone",m.id); Cl.cool[tag]=c+60; return
                end
            end
        end
    end
    Cl.next=c+30
end

-- ===================== guild: check-in, chest, quests, boss reward (GuildUI calls); boss fights go through the mode controller =====================
function F.gbTries()
    local v=R.Guild.view
    local b=type(v)=="table" and type(v.guild)=="table" and v.guild.boss or nil
    return (type(b)=="table" and tonumber(b.tries)) or 0
end
function F.guildTick()
    local Gd=R.Guild; local c=clock()
    local p=F.invokeResult("guild",15)
    if p then
        local ok,r=F.reply(p)
        if p.tag=="view" then
            if ok then Gd.view=r; Gd.note=(type(r.guild)=="table") and "" or L("you are not in a guild","ยังไม่ได้อยู่กิลด์")
            else Gd.note=L("guild view: ","อ่านกิลด์ไม่ได้: ")..tostring(r) end
        else
            if ok then Gd.n=Gd.n+1; Gd.note=L("done: ","ทำแล้ว: ")..tostring(p.tag) else Gd.note=tostring(p.tag)..": "..tostring(r); Gd.cool[p.tag]=c+600 end
            Gd.viewAt=-1e9
        end
        return
    end
    if not (S.AutoGuild or S.AutoGBoss) or R.Inv.guild then return end
    if c-Gd.viewAt>=120 then Gd.viewAt=c; F.invoke("guild","Guild","view","view"); return end
    if not S.AutoGuild then return end
    local v=Gd.view; local g=type(v)=="table" and v.guild or nil
    if type(g)~="table" then return end
    local function free(tag) return not Gd.cool[tag] or c>=Gd.cool[tag] end
    if v.checked==false and free("checkin") then Gd.cool.checkin=c+60; F.invoke("guild","Guild","checkin","checkin"); return end
    if type(g.chest)=="table" and g.chest.claim and free("chest") then Gd.cool.chest=c+60; F.invoke("guild","Guild","chest","claim"); return end
    if type(g.boss)=="table" and g.boss.claim and free("bossclaim") then Gd.cool.bossclaim=c+60; F.invoke("guild","Guild","bossclaim","bossclaim"); return end
    local q=type(g.quests)=="table" and g.quests.list or nil
    for _,x in ipairs(type(q)=="table" and q or {}) do
        local tag="quest:"..tostring(x.id)
        if type(x)=="table" and not x.got and (tonumber(x.have) or 0)>=(tonumber(x.goal) or math.huge) and free(tag) then
            Gd.cool[tag]=c+60; F.invoke("guild","Guild",tag,"quest",x.id); return
        end
    end
end

-- ===================== knocked out: TRY AGAIN (the game's free restart; never a revive token or Robux) =====================
function F.retryTick()
    local Rt=R.Retry; local c=clock()
    local p=F.invokeResult("revive",15)
    if p then
        local ok,r=F.reply(p)
        if ok then Rt.n=Rt.n+1; Rt.note=L("restarted ","เริ่มใหม่แล้ว ")..Rt.n; R.Revive=nil
        else Rt.note=L("restart refused: ","เริ่มใหม่ไม่ได้: ")..tostring(r) end
        return
    end
    local V=R.Revive
    if not S.AutoRetry or not V or R.Inv.revive then return end
    local o=V.p
    local mine=(o.raid~=true or o.leader==nil) or o.leader==UID
    local tries=tonumber(o.tries)
    if not mine then Rt.note=L("raid: only the leader can restart","เรด: หัวห้องเท่านั้นที่เริ่มใหม่ได้"); return end
    if tries~=nil and tries<=0 then Rt.note=L("no restarts left","สิทธิ์เริ่มใหม่หมดแล้ว"); return end
    if F.leaveFor(F.want(F.now()),R.Mode) then Rt.note=L("not restarting: a higher mode wants you","ไม่เริ่มใหม่: มีโหมดที่สำคัญกว่ารออยู่"); return end
    if c-V.at<S.RetryDelay then return end
    if V.sentAt and c-V.sentAt<10 then return end
    if V.tries>=3 then return end
    V.tries=V.tries+1; V.sentAt=c
    F.invoke("revive","Revive","again","again")
end

-- ===================== best team: the game's own power (Meta.TeamPower = Meta.Power(Meta.FighterStats) with team auras) =====================
function F.bestTeam(d)
    local M=G.Meta; local Df=G.Defs
    if not M or not Df or type(d)~="table" or type(d.owned)~="table" then return nil end
    local size=tonumber(Df.TeamSize) or 4
    local list={}
    for k in pairs(d.owned) do
        if type(k)=="string" and type(Df.Chars)=="table" and Df.Chars[k] then
            local ok,st=pcall(M.FighterStats,d,k)
            if ok and type(st)=="table" then
                local ok2,pw=pcall(M.Power,st)
                if ok2 and tonumber(pw) then list[#list+1]={k=k,p=tonumber(pw),hp=tonumber(st.hp) or 0} end
            end
        end
    end
    if #list==0 then return nil end
    table.sort(list,function(a,b) if a.p~=b.p then return a.p>b.p end; return a.k<b.k end)
    local copy={}
    for k,v in pairs(d) do copy[k]=v end
    local function tp(team) copy.team=team; local ok,v=pcall(M.TeamPower,copy); return ok and tonumber(v) or 0 end
    local team={}
    for i=1,math.min(size,#list) do team[i]=list[i].k end
    local best=tp(team)
    -- auras change the team total: try swapping in the next strongest ones while the total goes up
    local pool={}
    for i=1,math.min(#list,12) do pool[#pool+1]=list[i].k end
    local improved,rounds=true,0
    while improved and rounds<6 do
        improved=false; rounds=rounds+1
        for i=1,#team do
            for _,k in ipairs(pool) do
                local inTeam=false
                for _,x in ipairs(team) do if x==k then inTeam=true end end
                if not inTeam then
                    local old=team[i]; team[i]=k
                    local v=tp(team)
                    if v>best then best=v; improved=true else team[i]=old end
                end
            end
        end
    end
    -- the first two stand in front: most HP first
    local hp={}
    for _,e in ipairs(list) do hp[e.k]=e.hp end
    table.sort(team,function(a,b) if (hp[a] or 0)~=(hp[b] or 0) then return (hp[a] or 0)>(hp[b] or 0) end; return a<b end)
    best=tp(team)
    local cur=tp(type(d.team)=="table" and d.team or {})
    copy.team=nil
    return team,best,cur
end
function F.sameTeam(a,b)
    if type(a)~="table" or type(b)~="table" or #a~=#b then return false end
    for i=1,#a do if a[i]~=b[i] then return false end end
    return true
end
-- SetTeam restarts the Infinite wave (the game says so), so it is only sent while idle in Infinite
function F.bestApply(force)
    local B=R.Best; local c=clock()
    local d=F.data()
    local team,best,cur=F.bestTeam(d)
    if not team then B.note=L("no data to rank champions yet","ยังไม่มีข้อมูลจัดอันดับตัวละคร"); return false end
    local names={}
    for _,k in ipairs(team) do names[#names+1]=F.charName(k) end
    B.preview=table.concat(names,", ")..L(" · power "," · พลัง ")..F.fmt(best)..L(" (now "," (ตอนนี้ ")..F.fmt(cur)..")"
    if F.sameTeam(team,d.team) then B.note=L("your team is already the best","ทีมตอนนี้ดีที่สุดแล้ว"); return false end
    if not force and best<=cur*(1+S.BestMargin/100) then B.note=L("best is not enough stronger to swap","ทีมที่ดีกว่าแรงกว่าไม่ถึงเกณฑ์ ไม่เปลี่ยน"); return false end
    if R.Mode~="inf" then B.note=L("waits for Infinite mode (changing the team restarts the wave)","รอโหมด Infinite (เปลี่ยนทีมแล้วเกมเริ่มเวฟใหม่)"); return false end
    if B.sentAt and c-B.sentAt<10 then return false end
    if F.fire("SetTeam",team) then
        B.sentAt=c; B.want=team; B.n=B.n+1
        B.note=L("best team sent: ","ส่งทีมที่ดีที่สุดแล้ว: ")..table.concat(names,", ")
    end
    return true
end
function F.bestTick()
    local B=R.Best; local c=clock()
    if B.want and B.sentAt then
        local d=F.data()
        if d and F.sameTeam(d.team,B.want) then B.want=nil; B.note=L("best team in use","ใช้ทีมที่ดีที่สุดแล้ว")
        elseif c-B.sentAt>8 then B.want=nil; B.note=L("the game has not shown the new team (unconfirmed)","เกมยังไม่แสดงทีมใหม่ (ยังไม่ยืนยัน)"); B.next=c+120 end
        return
    end
    if not S.AutoBest or c<B.next then return end
    B.next=c+60
    F.bestApply(false)
end

-- ===================== auction: watch up to 3 item names, bid the smallest raise the game allows, up to your max (spends gems) =====================
-- browse({cat,sort,page,q,buy}) -> {ok, list={id,g,sp,cur,nb,e,bo,top,mine}, closed, wait}; bid(id, amount); buynow(id, bo)
function F.aucName(g)
    if G.Auction and type(G.Auction.Name)=="function" then local ok,n=pcall(G.Auction.Name,g); if ok and type(n)=="string" then return n end end
    return "?"
end
function F.aucHeld(d, id)
    local ah=type(d)=="table" and type(d.ah)=="table" and d.ah or {}
    local hold=type(ah.hold)=="table" and ah.hold or {}
    local total,mine,n=0,0,0
    for k,v in pairs(hold) do
        local pv=type(v)=="table" and tonumber(v.p) or 0
        total=total+pv; n=n+1
        if k==id then mine=pv end
    end
    return total,mine,n
end
-- what to do with one entry for one rule: "buynow", amount | "bid", amount | nil, why
function F.aucPlan(e,rule,d,now)
    local A=G.Auction
    if type(e)~="table" or e.id==nil then return nil,"bad entry" end
    if e.mine then return nil,L("your own","ของคุณเอง") end
    local left=(tonumber(e.e) or 0)-now
    if left<=0 then return nil,L("ended","จบแล้ว") end
    local name=F.aucName(e.g)
    if not string.find(string.lower(name),string.lower(rule.q),1,true) then return nil,L("other item","ของอื่น") end
    local gems=tonumber(d.gems) or 0
    local total,mineHold,n=F.aucHeld(d,e.id)
    if S.AucBuyNow and A and type(A.CanBuyNow)=="function" and A.CanBuyNow(e) then
        local bo=tonumber(e.bo)
        if bo and bo<=rule.max then
            if gems<bo-mineHold then return nil,L("not enough gems for BUY NOW","เพชรไม่พอซื้อทันที") end
            return "buynow",bo
        end
    end
    if e.top then return nil,L("you are on top","คุณนำอยู่") end
    if S.AucEndMin>0 and left>S.AucEndMin*60 then return nil,L("ends later than your window","ยังไม่ถึงเวลาที่ตั้งให้บิด") end
    local amt=A and type(A.BidAt)=="function" and A.BidAt({cur=e.cur,sp=e.sp},1) or nil
    amt=tonumber(amt)
    if not amt then return nil,"no bid price" end
    if amt>rule.max then return nil,L("price over your max","ราคาเกินที่ตั้งไว้") end
    if gems<amt-mineHold then return nil,L("not enough gems","เพชรไม่พอ") end
    if S.AucBudget>0 and total+(amt-mineHold)>S.AucBudget then return nil,L("over your budget for bids","เกินงบที่ตั้งไว้สำหรับบิด") end
    local maxBids=A and tonumber(A.MaxBids) or 10
    if mineHold==0 and n>=maxBids then return nil,L("too many bids at once","บิดพร้อมกันเกินจำนวนที่เกมให้") end
    return "bid",amt
end
-- auction mail (Mail.List / Mail.Count(data) = data.mail.box): the game's CLAIM ALL = Auction("claim", "all")
function F.mailCount(d)
    if G.Mail and type(G.Mail.Count)=="function" then local ok,n=pcall(G.Mail.Count,d); if ok and tonumber(n) then return tonumber(n) end end
    local box=type(d)=="table" and type(d.mail)=="table" and type(d.mail.box)=="table" and d.mail.box or nil
    local n=0
    for _ in pairs(box or {}) do n=n+1 end
    return n
end
function F.aucTick()
    local Au=R.Auc; local c=clock()
    local p=F.invokeResult("auction",15)
    if p and p.tag=="claim" then
        local ok,r=F.reply(p)
        if ok then
            local n=tonumber(r.n) or 1; local gems=tonumber(r.gems) or 0; local full=tonumber(r.full) or 0
            Au.mailN=Au.mailN+n; Au.mailGems=Au.mailGems+gems
            Au.mailNote=L("claimed ","เคลมแล้ว ")..n..(gems>0 and (" · +"..F.fmt(gems)..L(" gems"," เพชร")) or "")
            if full>0 then Au.mailNote=Au.mailNote..L(" · no room in your bag for "," · กระเป๋าเต็ม ยังเหลือ ")..full; Au.mailNext=c+300 end
        else
            Au.mailNote=L("mail: ","เมล: ")..tostring(r); Au.mailNext=c+60
        end
        return
    end
    if not p and not R.Inv.auction and S.AucMail and c>=Au.mailNext then
        local d=F.data()
        local n=type(d)=="table" and F.mailCount(d) or 0
        -- after a claim, wait until the data shows the box changed (at most 3 s)
        if n>0 and not (Au.mailPrev and n>=Au.mailPrev and c-(Au.mailAt or 0)<3) then
            Au.mailPrev=n; Au.mailAt=c; Au.mailNext=c+5
            F.invoke("auction","Auction","claim","claim","all",nil)
            return
        end
        if n==0 then Au.mailPrev=nil end
    end
    if p then
        local ok,r=F.reply(p)
        if p.tag=="browse" then
            if ok then
                if r.closed then Au.note=L("the auction house is closed for now","ตลาดประมูลปิดอยู่ตอนนี้"); Au.next=c+60; return end
                Au.list=type(r.list)=="table" and r.list or {}; Au.listRule=Au.rule; Au.listAt=c
            else
                if type(p.r1)=="table" and p.r1.wait then Au.next=c+3 else Au.note=L("browse: ","ดูรายการไม่ได้: ")..tostring(r); Au.next=c+30 end
            end
        else
            local e=Au.pend
            if ok then
                if p.tag=="buynow" then Au.buys=Au.buys+1; Au.note=L("bought ","ซื้อแล้ว ")..(e and e.name or "?")..L(" - claim it in your mail"," - ไปเคลมในกล่องจดหมาย")
                    F.hook(L("Auction: bought ","ประมูล: ซื้อ ")..(e and e.name or "?"),F.fmt(e and e.amt or 0)..L(" gems"," เพชร"),0x4CF0B0)
                else Au.bids=Au.bids+1; Au.note=L("on top of ","นำอยู่ ")..(e and e.name or "?")..L(" with "," ด้วย ")..F.fmt(e and e.amt or 0) end
            else
                Au.note=tostring(p.tag)..": "..tostring(r)
                if e then Au.lastBid[e.id]=c+30 end -- the game said no: leave that one for 30 s
            end
            Au.pend=nil
        end
        return
    end
    if not S.AutoAuction then return end
    if R.Inv.auction or c<Au.next then return end
    local d=F.data()
    if type(d)~="table" then Au.note=L("waiting for game data","รอข้อมูลจากเกม"); return end
    if not G.Auction then Au.note=L("auction module not readable","อ่านโมดูลประมูลไม่ได้"); return end
    local okL,lv=pcall(G.Auction.Open,d,UID)
    if okL and lv==false then Au.note=L("the game opens the auction at level 50","เกมเปิดตลาดประมูลที่เลเวล 50"); Au.next=c+60; return end
    -- act on the list we have (bid / buy now), else browse the next rule
    if Au.list and Au.listRule and c-(Au.listAt or 0)<5 then
        local rule=S.AucRules[Au.listRule]
        local now=math.floor(F.now())
        local list=Au.list; Au.list=nil
        if rule and rule.q~="" and rule.max>0 then
            local best,bestAct,bestAmt,why=nil,nil,nil,nil
            for _,e in ipairs(list) do
                if not (Au.lastBid[e.id] and c<Au.lastBid[e.id]) then
                    local act,amt=F.aucPlan(e,rule,d,now)
                    -- a BUY NOW within the max is a sure win, so it comes before any bid; then the cheapest
                    local better=act and (not best or (act=="buynow" and bestAct~="buynow") or (act==bestAct and amt<bestAmt))
                    if better then best,bestAct,bestAmt=e,act,amt
                    elseif not act and not why and amt~=L("other item","ของอื่น") then why=amt end
                end
            end
            Au.seen[Au.listRule]=best and (F.aucName(best.g).." · "..F.fmt(bestAmt)) or (why or L("nothing matching","ไม่เจอของที่ตรง"))
            if best then
                Au.pend={id=best.id,name=F.aucName(best.g),amt=bestAmt}
                Au.next=c+1.2 -- Auction.BidGap is 1 s
                if bestAct=="buynow" then F.invoke("auction","Auction","buynow","buynow",best.id,bestAmt)
                else F.invoke("auction","Auction","bid","bid",best.id,bestAmt) end
                return
            end
        end
    end
    -- browse the next rule that has a name and a max
    for _=1,3 do
        Au.rule=(Au.rule%3)+1
        local rule=S.AucRules[Au.rule]
        if rule.q~="" and rule.max>0 then
            Au.next=c+S.AucEvery/3
            F.invoke("auction","Auction","browse","browse",{cat="all",sort="end",page=1,q=rule.q,buy=false},nil)
            return
        end
    end
    Au.note=L("type an item name and a max price first","ใส่ชื่อของและราคาสูงสุดก่อน")
    Au.next=c+5
end

-- ===================== Discord webhook (link only in your config file) =====================
function F.hook(title,desc,color)
    if not S.HookOn or S.Webhook=="" then return end
    local Hk=R.Hook
    if #Hk.queue>=20 then table.remove(Hk.queue,1) end
    Hk.queue[#Hk.queue+1]={title=tostring(title),desc=tostring(desc or ""),color=color or 0x844EFF}
end
function F.hookTick()
    local Hk=R.Hook; local c=clock()
    if Hk.busy or #Hk.queue==0 or c<Hk.next then return end
    if not S.HookOn or S.Webhook=="" then Hk.queue={}; return end
    local send=(type(syn)=="table" and syn.request) or (type(http)=="table" and http.request) or http_request or request
    if type(send)~="function" then Hk.note=L("your executor has no request()","ตัวรันไม่มี request()"); Hk.queue={}; return end
    local it=table.remove(Hk.queue,1)
    local body=jenc({content=(S.HookPing~="" and ("<@"..S.HookPing..">") or nil),
        embeds={{title=it.title,description=it.desc,color=it.color,footer={text="Tristan Hub "..VERSION.." · "..tostring(LP.Name)}}}})
    Hk.busy=true; Hk.next=c+2
    task.spawn(function()
        local ok,res=pcall(send,{Url=S.Webhook,Method="POST",Headers={["Content-Type"]="application/json"},Body=body})
        Hk.busy=false
        local code=ok and type(res)=="table" and tonumber(res.StatusCode) or nil
        if ok and (code==nil or (code>=200 and code<300)) then Hk.sent=Hk.sent+1; Hk.note=L("sent ","ส่งแล้ว ")..Hk.sent
        else Hk.note=L("send failed ","ส่งไม่ได้ ")..tostring(code or res) end
    end)
end

-- ===================== jobs =====================
-- v1.3.1: jobs run inline in the one worker thread (no new thread per job per tick: some executors leak them over hours).
-- No job waits; requests run in their own thread through F.invoke.
local function job(name,fn)
    if not R.Run or not R.Ready then return end
    if clock()-R.StartAt<3 then return end -- rule 3: nothing is sent in the first 3 s after load
    local ok,e=pcall(fn)
    if not ok then R.LastError=name..": "..tostring(e) end
end
HUB.job=job

-- ===================== status texts =====================
function F.wbText(now)
    if not G.WB then return L("World Boss module not readable","อ่านโมดูล World Boss ไม่ได้") end
    local up=F.wbUp(now)
    local t
    if up then
        local okL,left=pcall(G.WB.LeavesIn,now)
        t=(F.wbDead(now) and L("beaten","ล้มแล้ว") or L("here","บอสอยู่"))..L(" · leaves in "," · ไปอีก ")..F.mmss(okL and left or 0)
    else
        local okN,nx=pcall(G.WB.NextIn,now)
        t=L("gone · next in ","ยังไม่มา · มาอีก ")..F.mmss(okN and nx or 0)
    end
    local v=R.WB.view
    if type(v)=="table" and v.mine then t=t.."\n"..L("your damage: ","ดาเมจของคุณ: ")..F.fmt(v.mine)..(v.place and ("  #"..tostring(v.place)) or "") end
    t=t.."\n"..L("fights: ","จำนวนครั้งที่ตี: ")..R.WB.fights..(R.WB.note~="" and (" · "..R.WB.note) or "")
    local d=F.data()
    if d and tonumber(d.wbBags) and d.wbBags>0 then t=t.."\n"..L("loot bags: ","ถุงรางวัล: ")..tostring(d.wbBags) end
    if R.Bags.note~="" then t=t.." · "..R.Bags.note end
    return t
end
function F.rushText(now)
    local d=F.data()
    local rest=F.rushRest(d,now)
    local t=(rest>0) and (L("beasts resting · ","บอสพักอยู่ · ")..F.mmss(rest)) or L("ready","พร้อมลง")
    t=t.."\n"..L("runs: ","รอบที่ลง: ")..R.Rush.runs..L(" · cleared: "," · ผ่านครบ: ")..R.Rush.clears
    if R.Rush.note~="" then t=t.."\n"..R.Rush.note end
    return t
end
function F.storyText()
    local t=L("wins ","ชนะ ")..R.Story.wins..L(" · losses "," · แพ้ ")..R.Story.losses
    local lp=R.Story.last
    if type(lp)=="table" and lp.stage then t=t.."\n"..L("last: ","ด่านล่าสุด: ")..F.stageText(lp.stage,lp.diff)..(lp.win and L(" (win)"," (ชนะ)") or L(" (lost)"," (แพ้)")) end
    if R.Story.note~="" then t=t.."\n"..R.Story.note end
    return t
end
function F.raidText()
    local t=L("runs ","รอบ ")..R.Raid.runs..L(" · wins "," · ชนะ ")..R.Raid.wins
    local P=R.Party
    if type(P)=="table" then t=t.."\n"..L("party: ","ปาร์ตี้: ")..tostring(P.state).." · "..(type(P.members)=="table" and #P.members or "?").."/4"..(P.leader==UID and L(" (you lead)"," (คุณเป็นหัวห้อง)") or "") end
    if R.Raid.note~="" then t=t.."\n"..R.Raid.note end
    return t
end
function F.erText()
    local d=F.data(); local E=G.ER
    local parts={}
    if E and d then
        for _,k in ipairs(E.List or {}) do
            local okW,left=pcall(E.WinsLeft,d,k,d.day)
            local okT,team=pcall(E.TeamOf,d,k)
            local okK,good=pcall(E.TeamOk,d,k,G.Elements,okT and team or nil)
            parts[#parts+1]=F.erName(k).." "..tostring(okW and left or "?").."/3"..((okK and good) and "" or L(" (team not ready)"," (ทีมไม่ตรงธาตุ)"))
        end
    end
    local t=L("wins left today: ","สิทธิ์ที่เหลือวันนี้: ")..(#parts>0 and table.concat(parts,", ") or "—")
    t=t.."\n"..L("runs ","รอบ ")..R.ER.runs..L(" · wins "," · ชนะ ")..R.ER.wins
    if R.ER.note~="" then t=t.."\n"..R.ER.note end
    return t
end
function F.sumText()
    local M=R.Sum
    local d=F.data()
    local t=(S.AutoSummon and L("ON","เปิด") or L("Off","ปิด"))..L(" · requests "," · ส่งไป ")..M.n..L(" · champions "," · ได้ตัว ")..M.pulled
    local parts={}
    for i=6,2,-1 do if (M.got[i] or 0)>0 then parts[#parts+1]=RANK_NAME[i].." "..M.got[i] end end
    if #parts>0 then t=t.."\n"..table.concat(parts,"  ") end
    if d then
        t=t.."\n"..L("gems: ","เพชร: ")..F.fmt(d.gems)..L(" · cost "," · ราคา ")..F.fmt(F.sumCost(d,S.SumCount))
        local n=0
        if type(d.owned)=="table" then for _ in pairs(d.owned) do n=n+1 end end
        t=t..L(" · champions owned "," · ตัวที่มี ")..n
    end
    if M.note~="" then t=t.."\n"..M.note end
    return t
end
function F.prune()
    local c=clock()
    for _,t in ipairs({R.Raid.skip,R.ER.skip,R.Claim.cool,R.Guild.cool}) do
        for k,v in pairs(t) do if type(v)=="number" and v<c then t[k]=nil end end
    end
end
function F.health()
    local kb=nil
    pcall(function() kb=collectgarbage("count") end)
    local up=F.mmss(clock()-R.StartAt)
    return L("up ","รันมา ")..up..(kb and (L(" · hub+game Lua memory "," · หน่วยความจำ Lua ")..string.format("%.1f",kb/1024).." MB") or "")
end
function F.homeText()
    local now=F.now()
    if not R.Ready then
        local t=L("Starting: ","กำลังเริ่ม: ")..(R.Stage~="" and R.Stage or "…")
        if (R.BuildReport or "")~="" then t=t.."\n"..L("Window problems:\n","หน้าต่างมีปัญหา:\n")..R.BuildReport end
        return t
    end
    local t=L("Now: ","ตอนนี้: ")..F.modeText().."\n"..F.health()
    local w=F.want(now)
    if w then t=t..L(" · next: "," · งานถัดไป: ")..F.modeText(w) end
    t=t.."\nWorld Boss: "..(S.AutoWB and L("ON","เปิด") or L("Off","ปิด")).." · "..string.gsub(F.wbText(now),"\n.*","")
    t=t.."\nBoss Rush: "..(S.AutoRush and L("ON","เปิด") or L("Off","ปิด")).." · "..string.gsub(F.rushText(now),"\n.*","")
    t=t.."\n"..L("Story: ","เนื้อเรื่อง: ")..(S.AutoStory and L("ON","เปิด") or L("Off","ปิด")).." · "..string.gsub(F.storyText(),"\n.*","")
    t=t.."\n"..L("Raid: ","เรด: ")..(S.AutoRaid and L("ON","เปิด") or L("Off","ปิด")).." · "..string.gsub(F.raidText(),"\n.*","")
    t=t.."\nElement Rush: "..(S.AutoER and L("ON","เปิด") or L("Off","ปิด")).." · "..L("runs ","รอบ ")..R.ER.runs
    t=t.."\n"..L("Summon: ","สุ่ม: ")..string.gsub(F.sumText(),"\n.*","")
    if not F.data() then t=t.."\n"..L("Waiting for the game's data (it comes with the next change).","รอข้อมูลผู้เล่นจากเกม (จะมาตอนมีอะไรเปลี่ยน)") end
    if R.LastError~="" then t=t.."\n"..L("Last problem: ","ปัญหาล่าสุด: ")..R.LastError end
    if (R.BuildReport or "")~="" then t=t.."\n"..L("Window problems:\n","หน้าต่างมีปัญหา:\n")..R.BuildReport end
    if #R.ModFail>0 then t=t.."\n"..L("Game modules not read: ","โมดูลเกมที่อ่านไม่ได้: ")..table.concat(R.ModFail,", ") end
    return t
end

-- ===================== window =====================
--[[NEKOUI-BEGIN]]
-- Tristan's own window. v4.6.0 (user 21:22, CLAUDE_UI_REDESIGN_BLUEPRINT Phase 1, VALEN HUB look): neutral obsidian dark, a 44 px
-- header (window dots, logo, title, breadcrumb, search icon, bell, profile), ONE sidebar level (group headers + tab rows with a dot when
-- something there is on), no sub-tab bar and no log bar, flat rows (no box in a box, no icon tiles, no glowing main switch), the
-- description of a switch / slider / list / box / button in a tooltip on hover, paragraphs (live status) still show their text inline.
-- Same calls as before (WindUI-style): CreateWindow, Window:Category/Tab/Tag/SetToggleKey/SetBackgroundTransparency/
-- SetBackgroundImageTransparency/SetSummary/SetTicker/OpenInbox/ClearInbox/Destroy, category:Tab, Tab:Section/Select/Dashboard,
-- Section:Toggle/Slider/Dropdown/Input/Button/Paragraph/Stats/OrderList/Grid, element :Set/:Select/:Refresh/:SetDesc/:SetTitle/:Get/
-- :Focus/:Update, Lib:Notify/SetTheme/GetThemes, Lib.Show(value).
local function NekoUILib(deps)
    local TweenService,UIS=deps.TweenService,deps.UIS
    local Lib: any={Accent=Color3.fromHex("#844EFF"),_paint={},_windows={}}
    -- v4.6.0: Purple is the default; the old names stay so saved settings still load ("Arcane" now means the same purple)
    Lib.Themes={Purple="#844EFF",Arcane="#844EFF",Mint="#4CF0B0",Violet="#8B7CFF",Sakura="#FF6FB5",Sky="#59C8FF",Amber="#FFB547"}
    Lib.Show=function(v) return tostring(v) end -- the hub replaces this: ids -> the names the game shows
    local C={bg=Color3.fromHex("#0D0D11"),side=Color3.fromHex("#0B0B0F"),card=Color3.fromHex("#141419"),card2=Color3.fromHex("#1B1B22"),
        line=Color3.fromHex("#22222A"),text=Color3.fromHex("#F2F2F7"),sub=Color3.fromHex("#8E8EA0"),dim=Color3.fromHex("#5E5E70"),
        off=Color3.fromHex("#2A2A35"),dark=Color3.fromHex("#0D0D11"),amber=Color3.fromHex("#F4CD7A"),red=Color3.fromHex("#FF5C7A"),
        violet=Color3.fromHex("#B99AFF"),mint=Color3.fromHex("#79E6C1"),rose=Color3.fromHex("#FF91B8"),silver=Color3.fromHex("#E2E8F0"),
        rowOn=Color3.fromHex("#1C1C24")}
    C.danger=Color3.fromHex("#E11D48"); C.gold=C.amber
    C.para=Color3.fromHex("#101015"); C.field=Color3.fromHex("#1B1B22"); C.fieldLine=Color3.fromHex("#282832"); C.div=Color3.fromHex("#1E1E26")
    Lib.Colors=C
    local ICON_PAL={function() return Lib.Accent end,function() return C.amber end,function() return C.mint end,function() return C.violet end,function() return C.rose end}
    local FONT,FONTB=Enum.Font.Gotham,Enum.Font.GothamBold
    pcall(function() FONT=Enum.Font.BuilderSans; FONTB=Enum.Font.BuilderSansBold end)
    -- Thai (user 04:22 "Thai is a bit hard to read"): Thai glyphs come from Roblox's fallback font; bold at 10-12 px runs the letters
    -- together. Thai mode: small text one size up, medium weight instead of bold below 15 px, a little more line height, lighter grey.
    local FONTM=FONT
    pcall(function() FONTM=Enum.Font.BuilderSansMedium end)
    local THAI=deps.Thai==true
    Lib.Thai=THAI
    C.hov=Color3.fromHex("#1C1C24"); C.hov2=Color3.fromHex("#16161C")
    if THAI then C.sub=Color3.fromHex("#A3A3B5") end
    local function new(class,props,parent)
        local o=Instance.new(class)
        for k,v in pairs(props or {}) do o[k]=v end
        if parent then o.Parent=parent end
        return o
    end
    local function corner(o,r) return new("UICorner",{CornerRadius=r and UDim.new(0,r) or UDim.new(1,0)},o) end
    local function stroke(o,c,t) return new("UIStroke",{Color=c,Thickness=t or 1,ApplyStrokeMode=Enum.ApplyStrokeMode.Border},o) end
    local function pad(o,t,r,b,l) return new("UIPadding",{PaddingTop=UDim.new(0,t),PaddingRight=UDim.new(0,r or t),PaddingBottom=UDim.new(0,b or t),PaddingLeft=UDim.new(0,l or r or t)},o) end
    local function vlist(o,gap) return new("UIListLayout",{Padding=UDim.new(0,gap or 0),SortOrder=Enum.SortOrder.LayoutOrder,FillDirection=Enum.FillDirection.Vertical},o) end
    local function hlist(o,gap) return new("UIListLayout",{Padding=UDim.new(0,gap or 0),SortOrder=Enum.SortOrder.LayoutOrder,FillDirection=Enum.FillDirection.Horizontal,VerticalAlignment=Enum.VerticalAlignment.Center},o) end
    local function label(props,parent)
        local o=new("TextLabel",{BackgroundTransparency=1,Font=FONT,TextColor3=C.text,TextSize=14,TextXAlignment=Enum.TextXAlignment.Left,TextYAlignment=Enum.TextYAlignment.Top,
            TextWrapped=true,RichText=false,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y},parent)
        for k,v in pairs(props) do o[k]=v end
        if THAI then
            local ts=tonumber(o.TextSize) or 14
            if ts<=14 then o.TextSize=ts+1 end
            if o.Font==FONTB and ts<15 then o.Font=FONTM end
            if o.TextWrapped then pcall(function() o.LineHeight=1.12 end) end
        end
        return o
    end
    -- long descriptions: first part shown, the rest behind "more" (user 04:22 readability)
    local function shortText(t)
        t=tostring(t or "")
        -- characters, not bytes (Thai is 3 bytes each); no utf8 library needed
        local LIM=THAI and 64 or 96
        local n,cutB=0,#t+1
        for pos in string.gmatch(t,"()[^\128-\191]") do n=n+1; if n==LIM+1 then cutB=pos end end
        if n<=LIM then return t,false end
        local head=string.sub(t,1,cutB-1)
        local best=nil
        for _,pat in ipairs({"%. ","%) ",": "," %- "," · ","; "}) do
            local i=1
            while true do local a,b=string.find(head,pat,i); if not a then break end; if a>#head*0.45 then best=math.max(best or 0,a) end; i=b+1 end
        end
        if best then return string.sub(t,1,best),true end
        local sp=nil
        local i=1
        while true do local a=string.find(head," ",i,true); if not a then break end; sp=a; i=a+1 end
        if sp and sp>#head*0.6 then head=string.sub(head,1,sp-1) end
        return head.."…",true
    end
    local DESC_SET=setmetatable({},{__mode="k"})
    local function tween(o,t,props) pcall(function() TweenService:Create(o,TweenInfo.new(t,Enum.EasingStyle.Quad,Enum.EasingDirection.Out),props):Play() end) end
    local function paint(fn) Lib._paint[#Lib._paint+1]=fn; pcall(fn) end -- re-run on theme change
    local order=0
    local function nextOrder() order=order+1; return order end
    local function clickable(o) -- a full-size invisible button over a frame
        return new("TextButton",{BackgroundTransparency=1,Text="",Size=UDim2.fromScale(1,1),ZIndex=(o.ZIndex or 1)+5,AutoButtonColor=false},o)
    end
    local function connect(list,sig,fn) local ok,c=pcall(function() return sig:Connect(fn) end); if ok and c and list then list[#list+1]=c end; return c end
    -- hover: the frame lightens while the pointer is over it (base() = its colour now, so selected things stay selected)
    local function hover(list,btn,target,base,hov)
        local ok1,e1=pcall(function() return btn.MouseEnter end)
        local ok2,e2=pcall(function() return btn.MouseLeave end)
        if ok1 and e1 then connect(list,e1,function() tween(target,.12,{BackgroundColor3=hov or C.hov}) end) end
        if ok2 and e2 then connect(list,e2,function() tween(target,.18,{BackgroundColor3=base()}) end) end
    end
    -- ripple: a soft circle grows from the middle of a pressed row
    local function ripple(host)
        pcall(function()
            local w=math.max(host.AbsoluteSize.X,40)
            local rp=new("Frame",{Size=UDim2.fromOffset(0,0),Position=UDim2.fromScale(.5,.5),AnchorPoint=Vector2.new(.5,.5),BackgroundColor3=Lib.Accent,BackgroundTransparency=.82,BorderSizePixel=0,ZIndex=(host.ZIndex or 1)+1},host)
            corner(rp)
            tween(rp,.45,{Size=UDim2.fromOffset(w*1.2,w*1.2),BackgroundTransparency=1})
            task.delay(.5,function() pcall(function() rp:Destroy() end) end)
        end)
    end
    -- Activated fires for mouse, touch and gamepad, also when the pointer moved a little while pressed (MouseButton1Click then often does not:
    -- user 02:43 "buttons get stuck"). 0.15 s debounce so one press is one action.
    local function onClick(list,btn,fn)
        local last=-1
        local ok,sig=pcall(function() return btn.Activated end)
        if not ok or not sig then sig=btn.MouseButton1Click end
        return connect(list,sig,function(...)
            local t=os.clock(); if t-last<0.15 then return end; last=t
            fn(...)
        end)
    end
    local function chevron(parent,color,props)
        local h=new("Frame",{BackgroundTransparency=1,Size=UDim2.fromOffset(12,12)},parent)
        for k,v in pairs(props or {}) do h[k]=v end
        local a=new("Frame",{Size=UDim2.fromOffset(6,2),Position=UDim2.fromOffset(1,5),Rotation=45,BackgroundColor3=color,BorderSizePixel=0},h)
        local b=new("Frame",{Size=UDim2.fromOffset(6,2),Position=UDim2.fromOffset(5,5),Rotation=-45,BackgroundColor3=color,BorderSizePixel=0},h)
        local ch: any={Frame=h}
        function ch:Dir(d) h.Rotation=(d=="up" and 180) or (d=="right" and -90) or 0 end
        function ch:Color(c) a.BackgroundColor3=c; b.BackgroundColor3=c end
        return ch
    end
    -- v4.1.4 (user 05:21: Champions / Modes showed the same odd diamond): simple icons drawn from frames, no image to load.
    -- "draw:crown" and "draw:trophy"; DRAWN[icon] = function(color) recolours it (selected = accent).
    local DRAWN=setmetatable({},{__mode="k"})
    local DRAW_SHAPES={
        crown={{2,11,18,6,1},{2,18,18,2,1},{4,10,5,5,0,45},{11,8,6,6,0,45},{18,10,5,5,0,45}},
        trophy={{5,2,12,10,4},{2,4,4,6,2},{16,4,4,6,2},{10,12,2,4,0},{6,16,10,3,1}},
        star={{11,11,11,11,2,45},{11,11,11,11,2,90}}, -- v4.7.6: eight-point star (two turned squares)
    }
    local function drawIcon(parent,kind,size,props)
        local shapes=DRAW_SHAPES[kind]; if not shapes then return nil end
        local box=new("Frame",{BackgroundTransparency=1,Size=UDim2.fromOffset(22,22)},parent)
        new("UIScale",{Scale=(tonumber(size) or 22)/22},box)
        local parts={}
        for _,sh in ipairs(shapes) do
            local f=new("Frame",{BorderSizePixel=0,BackgroundColor3=C.sub,Size=UDim2.fromOffset(sh[3],sh[4])},box)
            if sh[6] then f.AnchorPoint=Vector2.new(.5,.5); f.Position=UDim2.fromOffset(sh[1],sh[2]); f.Rotation=sh[6]
            else f.Position=UDim2.fromOffset(sh[1],sh[2]) end
            if (sh[5] or 0)>0 then corner(f,sh[5]) end
            parts[#parts+1]=f
        end
        for k,v in pairs(props or {}) do if k~="Letter" and k~="ImageColor3" then box[k]=v end end
        DRAWN[box]=function(col) for _,f in ipairs(parts) do f.BackgroundColor3=col end end
        return box
    end
    Lib._drawn=DRAWN
    -- an icon: an image id from the game (rbxassetid://...) or, without one, the first letter on a tinted tile
    -- first character of a text, whole (a Thai letter is 3 bytes; cutting 1 byte drew the broken-glyph box, user 03:23)
    local function firstChar(t)
        t=tostring(t or "")
        local a=string.match(t,"^[%w]"); if a then return string.upper(a) end
        return string.match(t,"^[\194-\244][\128-\191]*") or "?"
    end
    -- a GUI is only loaded by Roblox while it can be seen; walk up the Visible chain
    local function shown(o)
        local x=o
        while x and not x:IsA("LayerCollector") do
            if x:IsA("GuiObject") and not x.Visible then return false end
            x=x.Parent
        end
        return x~=nil
    end
    local function icon(parent,img,size,props)
        local o
        if type(img)=="string" and string.sub(img,1,5)=="draw:" then
            local d=drawIcon(parent,string.sub(img,6),size,props)
            if d then return d end
            img=nil
        end
        if type(img)=="string" and img~="" then
            o=new("ImageLabel",{BackgroundTransparency=1,Image=img,Size=UDim2.fromOffset(size,size),ScaleType=Enum.ScaleType.Fit},parent)
        else
            o=new("TextLabel",{BackgroundTransparency=1,Text=firstChar(props and props.Letter),Font=FONTB,TextSize=math.floor(size*0.7),
                TextColor3=C.sub,Size=UDim2.fromOffset(size,size)},parent)
        end
        local isImg=o:IsA("ImageLabel")
        for k,v in pairs(props or {}) do
            if k~="Letter" and (isImg or k~="ImageColor3") then o[k]=v end -- ImageColor3 only exists on images
        end
        if isImg then
            -- an image that has been on screen for 5 s and still did not load shows its first letter instead.
            -- v4.4.4: count only time on screen (icons on closed tabs are not loaded by Roblox; before, they all fell back after 4 s)
            task.spawn(function() pcall(function()
                local onScreen=0
                for _=1,600 do
                    task.wait(1)
                    if not o.Parent then return end
                    if o.IsLoaded then return end
                    if shown(o) then onScreen=onScreen+1 end
                    if onScreen>=5 then
                        o.ImageTransparency=1
                        new("TextLabel",{BackgroundTransparency=1,Text=firstChar(props and props.Letter),Font=FONTB,TextSize=math.floor(size*0.7),TextColor3=props and props.ImageColor3 or C.sub,Size=UDim2.fromScale(1,1)},o)
                        return
                    end
                end
            end) end)
        end
        return o
    end

    function Lib:GetThemes() return Lib.Themes end
    function Lib:SetTheme(name)
        local hex=Lib.Themes[name]; if not hex then return end
        Lib.Accent=Color3.fromHex(hex)
        for _,fn in ipairs(Lib._paint) do pcall(fn) end
    end
    -- v4.7.0 (VALEN "Custom Accent Color"): any #RRGGBB as the accent; repaints like a theme change
    function Lib:SetAccentHex(hex)
        local ok,c=pcall(Color3.fromHex,tostring(hex or ""))
        if not ok or c==nil then return false end
        Lib.Accent=c
        for _,fn in ipairs(Lib._paint) do pcall(fn) end
        return true
    end
    -- v4.7.0 (VALEN "Font"): swap the window's regular / medium / bold fonts in place; new controls use the new ones
    Lib.Fonts={["Builder Sans"]={"BuilderSans","BuilderSansMedium","BuilderSansBold"},Gotham={"Gotham","GothamMedium","GothamBold"},
        Montserrat={"Montserrat","MontserratMedium","MontserratBold"},["Source Sans"]={"SourceSans","SourceSansSemibold","SourceSansBold"},
        Arimo={"Arimo","Arimo","ArimoBold"},Ubuntu={"Ubuntu","Ubuntu","Ubuntu"}}
    function Lib:SetFont(name)
        local f=Lib.Fonts[name]; if not f then return false end
        local okR,r=pcall(function() return Enum.Font[f[1]] end); local okM,m=pcall(function() return Enum.Font[f[2]] end); local okB,b=pcall(function() return Enum.Font[f[3]] end)
        if not (okR and okM and okB and r and m and b) then return false end
        local map={}
        map[FONT]=r; map[FONTM]=m; map[FONTB]=b
        for _,w in ipairs(Lib._windows) do
            pcall(function()
                for _,o in ipairs(w.Gui:GetDescendants()) do
                    if o:IsA("TextLabel") or o:IsA("TextButton") or o:IsA("TextBox") then local nf=map[o.Font]; if nf then o.Font=nf end end
                end
            end)
        end
        FONT,FONTM,FONTB=r,m,b
        return true
    end
    function Lib:Notify(o)
        for _,w in ipairs(Lib._windows) do
            if w._toasts and not o.NoToast then w:_toast(o) end -- v4.1.2: the hub can switch pop-ups / the bell list off
            if w._inboxAdd and not o.NoInbox then w:_inboxAdd(o) end
        end
    end

    function Lib:CreateWindow(opts)
        local W: any={_conns={},_tabs={},_cats={},_search={},_inbox={},_unread=0,_visible=true,_key=Enum.KeyCode.LeftControl}
        Lib._windows[#Lib._windows+1]=W
        local parent=nil
        pcall(function() if type(deps.gethui)=="function" then parent=deps.gethui() end end)
        if not parent then pcall(function() parent=game:GetService("CoreGui") end) end
        local gui=new("ScreenGui",{Name="TristanHub",ResetOnSpawn=false,ZIndexBehavior=Enum.ZIndexBehavior.Sibling,IgnoreGuiInset=true,DisplayOrder=60})
        pcall(function() gui:SetAttribute("TristanHub",true) end)
        local ok=pcall(function() gui.Parent=parent end)
        if not ok or not gui.Parent then pcall(function() gui.Parent=deps.LP:WaitForChild("PlayerGui",5) end) end
        W.Gui=gui
        local scale=new("UIScale",{Scale=1},gui)
        local userScale=1 -- v4.7.0 (VALEN "UI Scale")
        local function fit()
            local vp=workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1280,720)
            scale.Scale=math.clamp(math.min(vp.X/940,vp.Y/600),0.5,1)*userScale
        end
        function W:SetUserScale(pct) userScale=math.clamp((tonumber(pct) or 100)/100,0.6,1.4); pcall(fit) end
        pcall(fit)
        pcall(function() connect(W._conns,workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"),fit) end)

        local WW,WH=900,560
        local SIDE,HEAD=152,44
        local main=new("Frame",{Name="Main",Size=UDim2.fromOffset(WW,WH),Position=UDim2.fromScale(.5,.5),AnchorPoint=Vector2.new(.5,.5),BackgroundColor3=C.bg,BorderSizePixel=0,ClipsDescendants=true},gui)
        corner(main,12); stroke(main,C.line,1)
        W.Main=main
        do -- a faint watermark of three rings, behind everything (no small diamonds: user 07:30)
            local mc=new("Frame",{Name="MagicCircle",BackgroundTransparency=1,Size=UDim2.fromOffset(360,360),Position=UDim2.new(1,-130,1,-130),AnchorPoint=Vector2.new(.5,.5),ZIndex=0},main)
            for _,r in ipairs({360,290,220}) do
                local ring=new("Frame",{BackgroundTransparency=1,Size=UDim2.fromOffset(r,r),Position=UDim2.fromScale(.5,.5),AnchorPoint=Vector2.new(.5,.5),ZIndex=0},mc); corner(ring)
                local rs=stroke(ring,C.violet,1); rs.Transparency=.93
            end
        end
        local pop=new("UIScale",{Scale=1},main) -- open / restore: a short grow-in

        -- ---------- header: window dots, logo, title + breadcrumb, search icon, bell, profile ----------
        local header=new("Frame",{Name="Header",Size=UDim2.new(1,0,0,HEAD),BackgroundTransparency=1},main)
        new("Frame",{Size=UDim2.new(1,0,0,1),Position=UDim2.new(0,0,1,-1),BackgroundColor3=C.line,BorderSizePixel=0},header)
        local mini,fab -- set below
        local function show(v)
            local was=main.Visible
            W._visible=v; main.Visible=v; mini.Visible=false; fab.Visible=not v
            if v and not was then pop.Scale=.96; tween(pop,.2,{Scale=1}) end
        end
        local function minimise() main.Visible=false; fab.Visible=false; mini.Visible=true; W._visible=false end
        -- v4.7.0 (VALEN "Background & backdrop"): falling snow / petals behind the cards, and a dark tint over the game behind the window.
        -- About 26 small frames moved 24 times a second, only while the window is open and a weather is chosen.
        do
            local fxl=new("Frame",{Name="Weather",BackgroundTransparency=1,Size=UDim2.fromScale(1,1),ZIndex=0,Visible=false},main)
            local tint=new("Frame",{Name="Backdrop",BackgroundColor3=Color3.new(0,0,0),BackgroundTransparency=1,BorderSizePixel=0,Size=UDim2.fromScale(1,1),ZIndex=0,Visible=false},gui)
            local flakes,kind,tintPct={},"None",0
            local function build()
                for _,f in ipairs(flakes) do pcall(function() f.o:Destroy() end) end
                flakes={}
                if kind=="None" then return end
                local sak=kind=="Sakura"
                for i=1,26 do
                    local sz=sak and math.random(4,6) or math.random(2,4)
                    local o=new("Frame",{Size=UDim2.fromOffset(sz,sz),BackgroundColor3=sak and Color3.fromHex("#FFB7D5") or Color3.new(1,1,1),
                        BackgroundTransparency=sak and .25 or (.35+math.random()*.4),BorderSizePixel=0,ZIndex=0},fxl)
                    corner(o)
                    flakes[i]={o=o,x=math.random(),y=math.random(),v=(sak and .035 or .05)+math.random()*.06,w=.6+math.random()*1.2,p=math.random()*6.28,a=sak and .02 or .008}
                end
            end
            function W:SetWeather(k) kind=(k=="Snow" or k=="Sakura") and k or "None"; fxl.Visible=kind~="None"; build() end
            function W:SetTint(pct) tintPct=math.clamp(tonumber(pct) or 0,0,80); tint.BackgroundTransparency=1-tintPct/100 end
            task.spawn(function()
                local last=os.clock()
                while gui.Parent do
                    local t=os.clock(); local dt=math.min(.25,t-last); last=t
                    tint.Visible=main.Visible~=false and tintPct>0
                    if kind~="None" and main.Visible~=false then
                        for _,f in ipairs(flakes) do
                            f.y=f.y+f.v*dt
                            if f.y>1.03 then f.y=-.03; f.x=math.random() end
                            f.o.Position=UDim2.fromScale(f.x+math.sin(t*f.w+f.p)*f.a,f.y)
                        end
                        task.wait(1/24)
                    else task.wait(.3) end
                end
            end)
        end
        local dotsCol={Color3.fromHex("#FF5F57"),Color3.fromHex("#FEBC2E"),Color3.fromHex("#28C840")}
        local dotFns={function() show(false) end,function() minimise() end,function() main.Position=UDim2.fromScale(.5,.5); pop.Scale=.96; tween(pop,.2,{Scale=1}) end}
        for i=1,3 do
            local d=new("TextButton",{Size=UDim2.fromOffset(12,12),Position=UDim2.new(0,14+(i-1)*19,.5,0),AnchorPoint=Vector2.new(0,.5),BackgroundColor3=dotsCol[i],AutoButtonColor=false,Text="",BorderSizePixel=0,ZIndex=3},header)
            corner(d); onClick(W._conns,d,dotFns[i])
        end
        -- the white cat (drawn from frames, no image to upload), drawn at 48 and scaled to 26
        local logo=new("Frame",{Name="Logo",Size=UDim2.fromOffset(48,48),Position=UDim2.new(0,76,.5,0),AnchorPoint=Vector2.new(0,.5),BackgroundColor3=C.card2,BorderSizePixel=0},header)
        new("UIScale",{Scale=26/48},logo); corner(logo); local lst=stroke(logo,Lib.Accent,3)
        paint(function() lst.Color=Lib.Accent end)
        do
            local W0=Color3.fromHex("#F4F8FF")
            for _,x in ipairs({14,26}) do new("Frame",{Size=UDim2.fromOffset(9,9),Position=UDim2.fromOffset(x,14),Rotation=45,BackgroundColor3=W0,BorderSizePixel=0},logo) end
            local face=new("Frame",{Size=UDim2.fromOffset(24,20),Position=UDim2.fromOffset(12,17),BackgroundColor3=W0,BorderSizePixel=0},logo); corner(face,10)
            for _,x in ipairs({6,14}) do local e=new("Frame",{Size=UDim2.fromOffset(4,4),Position=UDim2.fromOffset(x,8),BackgroundColor3=Lib.Accent,BorderSizePixel=0},face); corner(e); paint(function() e.BackgroundColor3=Lib.Accent end) end
        end
        local titleRow=new("Frame",{BackgroundTransparency=1,Size=UDim2.fromOffset(300,18),Position=UDim2.fromOffset(112,6)},header); hlist(titleRow,8)
        label({Name="Title",LayoutOrder=1,Text=opts.Title or "Tristan Hub",Font=FONTB,TextSize=13,Size=UDim2.fromOffset(0,18),AutomaticSize=Enum.AutomaticSize.X,TextWrapped=false,TextYAlignment=Enum.TextYAlignment.Center},titleRow)
        local tagHolder=new("Frame",{LayoutOrder=2,BackgroundTransparency=1,Size=UDim2.fromOffset(0,18),AutomaticSize=Enum.AutomaticSize.X},titleRow); hlist(tagHolder,6)
        local crumb=label({Text=tostring(opts.Author or ""),TextSize=10,TextColor3=C.sub,Position=UDim2.fromOffset(112,24),Size=UDim2.fromOffset(320,14),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},header)
        local function setCrumb(tabTitle) crumb.Text=tostring(opts.Author or "")..(tabTitle and tabTitle~="" and ("  /  "..tabTitle) or "") end
        -- right: bell + profile
        local right=new("Frame",{BackgroundTransparency=1,Size=UDim2.new(0,330,1,0),Position=UDim2.new(1,-12,0,0),AnchorPoint=Vector2.new(1,0)},header)
        local rl=hlist(right,8); rl.HorizontalAlignment=Enum.HorizontalAlignment.Right
        local function iconBtn(ord,parentF)
            local b=new("TextButton",{LayoutOrder=ord,Size=UDim2.fromOffset(28,28),BackgroundColor3=C.hov,BackgroundTransparency=1,AutoButtonColor=false,Text="",BorderSizePixel=0},parentF or right)
            corner(b,7)
            pcall(function()
                connect(W._conns,b.MouseEnter,function() tween(b,.12,{BackgroundTransparency=0}) end)
                connect(W._conns,b.MouseLeave,function() tween(b,.15,{BackgroundTransparency=1}) end)
            end)
            return b
        end
        local bell=iconBtn(1)
        do
            local b1=new("Frame",{Size=UDim2.fromOffset(10,9),Position=UDim2.fromOffset(9,7),BackgroundTransparency=1},bell); corner(b1,4); stroke(b1,C.sub,2)
            new("Frame",{Size=UDim2.fromOffset(14,2),Position=UDim2.fromOffset(7,16),BackgroundColor3=C.sub,BorderSizePixel=0},bell)
            new("Frame",{Size=UDim2.fromOffset(4,2),Position=UDim2.fromOffset(12,19),BackgroundColor3=C.sub,BorderSizePixel=0},bell)
        end
        local badge=new("TextLabel",{Visible=false,Size=UDim2.fromOffset(15,15),Position=UDim2.new(1,-5,0,-3),BackgroundColor3=C.red,Text="0",Font=FONTB,TextSize=9,TextColor3=C.text,ZIndex=4},bell); corner(badge)
        local prof=new("Frame",{LayoutOrder=2,BackgroundTransparency=1,Size=UDim2.fromOffset(0,32),AutomaticSize=Enum.AutomaticSize.X},right); hlist(prof,8)
        local av=new("Frame",{LayoutOrder=1,Size=UDim2.fromOffset(26,26),BackgroundColor3=Lib.Accent,BorderSizePixel=0},prof); corner(av)
        paint(function() av.BackgroundColor3=Lib.Accent end)
        local avTx=label({Text="?",Font=FONTB,TextSize=12,TextColor3=Color3.new(1,1,1),TextXAlignment=Enum.TextXAlignment.Center,TextYAlignment=Enum.TextYAlignment.Center,Size=UDim2.fromScale(1,1),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false},av)
        local online=new("Frame",{Size=UDim2.fromOffset(7,7),Position=UDim2.new(1,-6,1,-6),BackgroundColor3=Color3.fromHex("#28C840"),BorderSizePixel=0},av); corner(online); stroke(online,C.bg,1)
        local pcol=new("Frame",{LayoutOrder=2,BackgroundTransparency=1,Size=UDim2.fromOffset(0,30),AutomaticSize=Enum.AutomaticSize.X},prof); vlist(pcol,0).VerticalAlignment=Enum.VerticalAlignment.Center
        local acctName=label({LayoutOrder=1,Text="",Font=FONTB,TextSize=11,Size=UDim2.fromOffset(0,14),AutomaticSize=Enum.AutomaticSize.X,TextWrapped=false},pcol)
        local pillText=label({LayoutOrder=2,Text="…",TextSize=10,TextColor3=Lib.Accent,Size=UDim2.fromOffset(0,13),AutomaticSize=Enum.AutomaticSize.X,TextWrapped=false},pcol)
        paint(function() pillText.TextColor3=Lib.Accent end)
        pcall(function() acctName.Text=deps.LP.Name; avTx.Text=firstChar(deps.LP.Name) end)
        local acctSub={Text=""} -- v4.6.0: the old sidebar account line; its text now shows in the profile tooltip
        W._acctSub=acctSub

        -- search: a magnifier icon in the middle of the header; a click opens the box
        local searchBtn=iconBtn(0,header)
        searchBtn.Position=UDim2.new(.5,40,.5,0); searchBtn.AnchorPoint=Vector2.new(.5,.5)
        do
            local s1=new("Frame",{Size=UDim2.fromOffset(10,10),Position=UDim2.fromOffset(7,7),BackgroundTransparency=1},searchBtn); corner(s1); stroke(s1,C.sub,2)
            new("Frame",{Size=UDim2.fromOffset(6,2),Position=UDim2.fromOffset(15,18),Rotation=45,BackgroundColor3=C.sub,BorderSizePixel=0},searchBtn)
        end
        local searchBox=new("Frame",{Visible=false,Size=UDim2.fromOffset(240,28),Position=UDim2.new(.5,40,.5,0),AnchorPoint=Vector2.new(.5,.5),BackgroundColor3=C.field,BorderSizePixel=0,ZIndex=5},header)
        corner(searchBox,8); local sst=stroke(searchBox,C.fieldLine)
        local sIcon=new("Frame",{Size=UDim2.fromOffset(9,9),Position=UDim2.fromOffset(10,9),BackgroundTransparency=1,ZIndex=6},searchBox); corner(sIcon); stroke(sIcon,C.sub,2)
        local search=new("TextBox",{BackgroundTransparency=1,Size=UDim2.new(1,-36,1,0),Position=UDim2.fromOffset(28,0),Font=FONT,TextSize=12,TextColor3=C.text,PlaceholderColor3=C.dim,
            PlaceholderText=opts.SearchText or "Search",Text="",ClearTextOnFocus=false,TextXAlignment=Enum.TextXAlignment.Left,ZIndex=6},searchBox)
        local function openSearch(v)
            searchBox.Visible=v; searchBtn.Visible=not v
            if v then pcall(function() search:CaptureFocus() end) end
        end
        onClick(W._conns,searchBtn,function() openSearch(true) end)

        -- body
        local side=new("Frame",{Name="Side",Size=UDim2.new(0,SIDE,1,-HEAD),Position=UDim2.fromOffset(0,HEAD),BackgroundColor3=C.side,BorderSizePixel=0},main)
        new("Frame",{Size=UDim2.new(0,1,1,0),Position=UDim2.new(1,-1,0,0),BackgroundColor3=C.line,BorderSizePixel=0},side)
        local navList=new("ScrollingFrame",{BackgroundTransparency=1,BorderSizePixel=0,Size=UDim2.fromScale(1,1),CanvasSize=UDim2.new(),AutomaticCanvasSize=Enum.AutomaticSize.Y,ScrollBarThickness=0},side)
        pad(navList,8,8,10,8); vlist(navList,2)
        local navOrder=0
        local function nextNav() navOrder=navOrder+1; return navOrder end
        local pages=new("Frame",{Name="Pages",BackgroundTransparency=1,Size=UDim2.new(1,-SIDE,1,-HEAD),Position=UDim2.fromOffset(SIDE,HEAD)},main)
        -- v4.6.0: no log bar; the hub still calls SetTicker - the last line shows in the profile tooltip
        function W:SetTicker(t) W._tick=tostring(t or "") end

        -- mini bar (minimised) and the floating open button
        mini=new("Frame",{Name="Mini",Visible=false,Size=UDim2.fromOffset(0,38),AutomaticSize=Enum.AutomaticSize.X,Position=UDim2.new(.5,0,0,14),AnchorPoint=Vector2.new(.5,0),BackgroundColor3=C.bg,BorderSizePixel=0},gui)
        corner(mini,10); stroke(mini,C.line); pad(mini,0,6,0,6); hlist(mini,10)
        local mlogo=new("Frame",{LayoutOrder=1,Size=UDim2.fromOffset(26,26),BackgroundColor3=Lib.Accent,BorderSizePixel=0},mini); corner(mlogo)
        paint(function() mlogo.BackgroundColor3=Lib.Accent end)
        label({Text="T",Font=FONTB,TextSize=14,TextColor3=Color3.new(1,1,1),TextXAlignment=Enum.TextXAlignment.Center,TextYAlignment=Enum.TextYAlignment.Center,Size=UDim2.fromScale(1,1),AutomaticSize=Enum.AutomaticSize.None},mlogo)
        local miniText=label({LayoutOrder=2,Text="Tristan",Font=FONTB,TextSize=12,Size=UDim2.fromOffset(0,38),AutomaticSize=Enum.AutomaticSize.X,TextWrapped=false,TextYAlignment=Enum.TextYAlignment.Center},mini)
        local mexp=new("TextButton",{LayoutOrder=3,Size=UDim2.fromOffset(26,26),BackgroundColor3=C.card2,Text="+",Font=FONTB,TextSize=16,TextColor3=C.sub,BorderSizePixel=0},mini); corner(mexp,7)
        fab=new("TextButton",{Name="Open",Visible=false,Size=UDim2.fromOffset(42,42),Position=UDim2.new(0,14,.5,0),AnchorPoint=Vector2.new(0,.5),BackgroundColor3=Lib.Accent,Text="T",Font=FONTB,TextSize=18,TextColor3=Color3.new(1,1,1),BorderSizePixel=0},gui)
        corner(fab); paint(function() fab.BackgroundColor3=Lib.Accent end)
        onClick(W._conns,mexp,function() show(true) end)
        onClick(W._conns,fab,function() show(true) end)

        -- ---------- tooltip: the description of a control, next to the pointer after 0.25 s ----------
        local tipBox=new("Frame",{Name="Tooltip",Visible=false,Size=UDim2.fromOffset(270,0),AutomaticSize=Enum.AutomaticSize.Y,BackgroundColor3=C.card2,BorderSizePixel=0,ZIndex=60},main)
        corner(tipBox,8); stroke(tipBox,C.fieldLine); pad(tipBox,7,10,8,10)
        local tipLbl=label({Text="",TextSize=12,TextColor3=C.text,ZIndex=61},tipBox)
        local tipTok=0
        local function tipHide() tipTok=tipTok+1; tipBox.Visible=false end
        local function tipShow(txt)
            tipTok=tipTok+1; local my=tipTok
            task.delay(.25,function()
                if my~=tipTok then return end
                pcall(function()
                    tipLbl.Text=txt
                    local m=UIS:GetMouseLocation(); local s=scale.Scale
                    local x=(m.X-main.AbsolutePosition.X)/s+14; local y=(m.Y-main.AbsolutePosition.Y)/s+14
                    x=math.clamp(x,6,WW-280); if y>WH-90 then y=y-90 end
                    tipBox.Position=UDim2.fromOffset(x,y)
                end)
                tipBox.Visible=true
            end)
        end
        local function tipAttach(target,get)
            pcall(function()
                connect(W._conns,target.MouseEnter,function() local t=get(); if type(t)=="string" and t~="" then tipShow(t) end end)
                connect(W._conns,target.MouseLeave,tipHide)
            end)
        end
        tipAttach(prof,function()
            local parts={}
            if acctSub.Text~="" then parts[#parts+1]=acctSub.Text end
            if W._tick and W._tick~="" then parts[#parts+1]=W._tick end
            return table.concat(parts,"\n")
        end)

        -- inbox (bell): every notification, newest first
        local inboxPanel=new("Frame",{Name="Inbox",Visible=false,Size=UDim2.fromOffset(320,370),Position=UDim2.new(1,-12,0,HEAD+4),AnchorPoint=Vector2.new(1,0),BackgroundColor3=C.card,BorderSizePixel=0,ZIndex=20},main)
        corner(inboxPanel,10); stroke(inboxPanel,C.line)
        label({Text=opts.InboxTitle or "Notifications",Font=FONTB,TextSize=13,Position=UDim2.fromOffset(14,12),Size=UDim2.fromOffset(200,18),AutomaticSize=Enum.AutomaticSize.None,ZIndex=21},inboxPanel)
        local clearB=new("TextButton",{Size=UDim2.fromOffset(60,22),Position=UDim2.new(1,-12,0,10),AnchorPoint=Vector2.new(1,0),BackgroundColor3=C.field,Text=opts.ClearText or "Clear",Font=FONTB,TextSize=11,TextColor3=C.sub,BorderSizePixel=0,ZIndex=21},inboxPanel); corner(clearB,6)
        local inboxList=new("ScrollingFrame",{BackgroundTransparency=1,BorderSizePixel=0,Size=UDim2.new(1,-16,1,-46),Position=UDim2.fromOffset(8,40),CanvasSize=UDim2.new(),AutomaticCanvasSize=Enum.AutomaticSize.Y,ScrollBarThickness=3,ZIndex=21},inboxPanel)
        vlist(inboxList,4)
        local function drawInbox()
            for _,c in ipairs(inboxList:GetChildren()) do if c:IsA("Frame") then c:Destroy() end end
            for i,e in ipairs(W._inbox) do
                local f=new("Frame",{LayoutOrder=i,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y,BackgroundColor3=C.para,BorderSizePixel=0,ZIndex=22},inboxList); corner(f,6); pad(f,6,8,6,8); vlist(f,2)
                label({LayoutOrder=1,Text=e.time.."  "..e.title,Font=FONTB,TextSize=12,ZIndex=23},f)
                if e.text~="" then label({LayoutOrder=2,Text=e.text,TextSize=11,TextColor3=C.sub,ZIndex=23},f) end
            end
        end
        function W:_inboxAdd(o)
            table.insert(W._inbox,1,{time=os.date("%H:%M"),title=tostring(o.Title or ""),text=tostring(o.Content or "")})
            while #W._inbox>60 do table.remove(W._inbox) end
            if not inboxPanel.Visible then W._unread=W._unread+1 end
            badge.Visible=W._unread>0; badge.Text=W._unread>9 and "9+" or tostring(W._unread)
            if inboxPanel.Visible then drawInbox() end
        end
        onClick(W._conns,bell,function()
            inboxPanel.Visible=not inboxPanel.Visible
            if inboxPanel.Visible then W._unread=0; badge.Visible=false; drawInbox() end
        end)
        onClick(W._conns,clearB,function() W._inbox={}; drawInbox() end)
        function W:OpenInbox() show(true); inboxPanel.Visible=true; W._unread=0; badge.Visible=false; drawInbox() end
        function W:ClearInbox() W._inbox={}; W._unread=0; badge.Visible=false; drawInbox() end

        -- search: every element title/desc; a hit opens its tab, unfolds its section and scrolls to it
        local results=new("Frame",{Name="SearchResults",Visible=false,Size=UDim2.fromOffset(320,0),AutomaticSize=Enum.AutomaticSize.Y,BackgroundColor3=C.card,BorderSizePixel=0,ZIndex=20},main)
        corner(results,10); stroke(results,C.line); pad(results,6,6,6,6); vlist(results,4)
        local function place() results.Position=UDim2.fromOffset(searchBox.AbsolutePosition.X/scale.Scale-main.AbsolutePosition.X/scale.Scale-40,HEAD-2) end
        local function goTo(e)
            results.Visible=false; search.Text=""; openSearch(false)
            if e.tab then e.tab:Select() end
            if e.open then pcall(e.open,true) end
            task.defer(function() pcall(function()
                local pg=e.tab and e.tab._page
                if pg and e.row and e.row.Parent then
                    local y=e.row.AbsolutePosition.Y-pg.AbsolutePosition.Y+pg.CanvasPosition.Y
                    pg.CanvasPosition=Vector2.new(0,math.max(0,y/1-14))
                    local st=stroke(e.row,Lib.Accent,1.5)
                    task.delay(1.6,function() pcall(function() st:Destroy() end) end)
                end
            end) end)
        end
        connect(W._conns,search:GetPropertyChangedSignal("Text"),function()
            for _,c in ipairs(results:GetChildren()) do if c:IsA("TextButton") then c:Destroy() end end
            local q=string.lower(search.Text)
            if #q<2 then results.Visible=false; return end
            local n=0
            for _,e in ipairs(W._search) do
                if n>=8 then break end
                if string.find(e.text,q,1,true) then
                    n=n+1
                    local b=new("TextButton",{LayoutOrder=n,Size=UDim2.new(1,0,0,38),BackgroundColor3=C.field,AutoButtonColor=true,Text="",BorderSizePixel=0,ZIndex=21},results); corner(b,6)
                    label({Text=e.title,Font=FONTB,TextSize=12,Position=UDim2.fromOffset(10,4),Size=UDim2.new(1,-20,0,16),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd,ZIndex=22},b)
                    label({Text=e.path,TextSize=10,TextColor3=C.sub,Position=UDim2.fromOffset(10,21),Size=UDim2.new(1,-20,0,13),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd,ZIndex=22},b)
                    onClick(nil,b,function() goTo(e) end)
                end
            end
            pcall(place)
            results.Visible=n>0
        end)
        connect(W._conns,search.Focused,function() sst.Color=Lib.Accent end)
        connect(W._conns,search.FocusLost,function()
            sst.Color=C.fieldLine
            task.delay(.25,function() if not search:IsFocused() then results.Visible=false; if search.Text=="" then openSearch(false) end end end)
        end)

        -- dragging by the header
        do
            local dragging,startPos,startIn=false,nil,nil
            connect(W._conns,header.InputBegan,function(i)
                if i.UserInputType==Enum.UserInputType.MouseButton1 or i.UserInputType==Enum.UserInputType.Touch then dragging=true;startIn=i.Position;startPos=main.Position end
            end)
            connect(W._conns,UIS.InputChanged,function(i)
                if dragging and (i.UserInputType==Enum.UserInputType.MouseMovement or i.UserInputType==Enum.UserInputType.Touch) then
                    local d=(i.Position-startIn)/scale.Scale
                    main.Position=UDim2.new(startPos.X.Scale,startPos.X.Offset+d.X,startPos.Y.Scale,startPos.Y.Offset+d.Y)
                end
            end)
            connect(W._conns,UIS.InputEnded,function(i) if i.UserInputType==Enum.UserInputType.MouseButton1 or i.UserInputType==Enum.UserInputType.Touch then dragging=false end end)
        end
        connect(W._conns,UIS.InputBegan,function(i,gp)
            if gp then return end
            if i.KeyCode==W._key then if mini.Visible then show(true) else show(not W._visible) end end
        end)

        -- toasts
        local toasts=new("Frame",{BackgroundTransparency=1,Size=UDim2.fromOffset(300,400),Position=UDim2.new(1,-16,1,-16),AnchorPoint=Vector2.new(1,1)},gui)
        local tl=vlist(toasts,8); tl.VerticalAlignment=Enum.VerticalAlignment.Bottom
        W._toasts=toasts
        function W:_toast(o)
            local col=(o.Type=="error" and C.red) or (o.Type=="warn" and C.amber) or Lib.Accent
            local dur=tonumber(o.Duration) or 4
            local card=new("Frame",{LayoutOrder=nextOrder(),Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y,BackgroundColor3=C.card,BorderSizePixel=0,BackgroundTransparency=1,ClipsDescendants=true},toasts)
            corner(card,10); local st=stroke(card,C.line)
            -- the texts live in "body" (the only thing the card sizes to); the colour stripe follows body's height (v4.1.2 fix)
            local body=new("Frame",{BackgroundTransparency=1,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y},card)
            pad(body,9,12,11,18); vlist(body,2)
            local stripe=new("Frame",{Size=UDim2.fromOffset(3,24),Position=UDim2.fromOffset(7,8),BackgroundColor3=col,BorderSizePixel=0},card); corner(stripe,2)
            local function fitStripe() pcall(function() stripe.Size=UDim2.fromOffset(3,math.max(8,(body.AbsoluteSize.Y or 40)-16)) end) end
            pcall(function() connect(W._conns,body:GetPropertyChangedSignal("AbsoluteSize"),fitStripe) end); fitStripe()
            local t1=label({Text=tostring(o.Title or ""),Font=FONTB,TextSize=13,TextTransparency=1,LayoutOrder=1},body)
            local t2=label({Text=tostring(o.Content or ""),TextSize=12,TextColor3=C.sub,TextTransparency=1,LayoutOrder=2,Visible=tostring(o.Content or "")~=""},body)
            local barBg=new("Frame",{LayoutOrder=99,Size=UDim2.new(1,0,0,2),BackgroundColor3=C.off,BorderSizePixel=0},body)
            local barFl=new("Frame",{Size=UDim2.fromScale(1,1),BackgroundColor3=col,BorderSizePixel=0},barBg)
            tween(card,.2,{BackgroundTransparency=0}); tween(t1,.2,{TextTransparency=0}); tween(t2,.2,{TextTransparency=0})
            pcall(function() TweenService:Create(barFl,TweenInfo.new(dur,Enum.EasingStyle.Linear),{Size=UDim2.fromScale(0,1)}):Play() end)
            task.delay(dur,function()
                tween(card,.3,{BackgroundTransparency=1}); tween(t1,.3,{TextTransparency=1}); tween(t2,.3,{TextTransparency=1}); pcall(function() st.Transparency=1 end)
                task.wait(.35); pcall(function() card:Destroy() end)
            end)
        end

        -- the version: small grey text next to the title (no green pill)
        function W:Tag(o)
            label({Text=tostring(o.Title or ""),TextSize=10,TextColor3=C.dim,Size=UDim2.fromOffset(0,18),AutomaticSize=Enum.AutomaticSize.X,TextWrapped=false,TextYAlignment=Enum.TextYAlignment.Center},tagHolder)
        end
        function W:SetToggleKey(k) if k then W._key=k end end
        function W:SetVisible(v) show(v==true) end -- v4.7.19
        function W:SetFont(n) return Lib:SetFont(n) end
        function W:SetAccentHex(h) return Lib:SetAccentHex(h) end
        function W:SetBackgroundTransparency(t) t=tonumber(t) or 0; main.BackgroundTransparency=t; side.BackgroundTransparency=t end
        function W:SetBackgroundImageTransparency() end
        function W:SetSummary(txt,sub)
            pillText.Text=tostring(txt or ""); miniText.Text=tostring(txt or "")
            if sub~=nil then acctSub.Text=tostring(sub) end
        end
        function W:Destroy()
            for _,c in ipairs(W._conns) do pcall(function() c:Disconnect() end) end
            pcall(function() gui:Destroy() end)
            for i,w in ipairs(Lib._windows) do if w==W then table.remove(Lib._windows,i); break end end
        end

        -- ---------- sidebar: group headers (Window:Category) and tab rows (category:Tab) ----------
        function W:Category(o)
            local cat: any={_tabs={},title=tostring(o.Title or ""),icon=o.Icon,standalone=o.Standalone==true}
            if not cat.standalone and cat.title~="" then
                local gh=new("Frame",{LayoutOrder=nextNav(),BackgroundTransparency=1,Size=UDim2.new(1,0,0,24)},navList)
                label({Text=string.upper(cat.title),Font=FONTB,TextSize=10,TextColor3=C.dim,Position=UDim2.fromOffset(10,0),Size=UDim2.new(1,-10,1,-4),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextYAlignment=Enum.TextYAlignment.Bottom},gh)
            end
            cat._on=0
            function cat:_bump(dn) cat._on=math.max(0,cat._on+dn) end
            function cat:Select(tab) local t=tab or cat._cur or cat._tabs[1]; if t then t:_show() end end
            W._cats[#W._cats+1]=cat
            function cat:Tab(to)
                local tab=W:_newTab(cat,to or {})
                cat._tabs[#cat._tabs+1]=tab
                if not W._first then W._first=tab; tab:_show() end
                return tab
            end
            return cat
        end
        -- old call (one tab per category): kept so WindUI-style code still works
        function W:Tab(o)
            local cat=W:Category({Title="",Standalone=true})
            return cat:Tab({Title=o.Title,Icon=o.Icon})
        end
        function W:_newTab(cat,o)
            local tab: any={title=tostring(o.Title or ""),cat=cat,_on=0}
            local pb=new("TextButton",{LayoutOrder=nextNav(),Size=UDim2.new(1,0,0,30),BackgroundColor3=C.hov,BackgroundTransparency=1,AutoButtonColor=false,Text="",BorderSizePixel=0},navList)
            corner(pb,8)
            local fill=new("Frame",{Size=UDim2.fromScale(1,1),BackgroundColor3=Lib.Accent,BackgroundTransparency=1,BorderSizePixel=0},pb); corner(fill,8)
            local fgr=nil
            pcall(function() fgr=new("UIGradient",{Transparency=NumberSequence.new(.45,.85)},fill) end)
            local pst=stroke(pb,Lib.Accent); pst.Transparency=1
            local ic=icon(pb,o.Icon or cat.icon,14,{Position=UDim2.new(0,10,.5,0),AnchorPoint=Vector2.new(0,.5),Letter=tab.title,ImageColor3=C.sub})
            local ptx=label({Text=tab.title,TextSize=12,TextColor3=C.sub,Position=UDim2.fromOffset(32,0),Size=UDim2.new(1,-50,1,0),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd,TextYAlignment=Enum.TextYAlignment.Center},pb)
            local dot=new("Frame",{Visible=false,Size=UDim2.fromOffset(5,5),Position=UDim2.new(1,-12,.5,0),AnchorPoint=Vector2.new(.5,.5),BackgroundColor3=Lib.Accent,BorderSizePixel=0},pb); corner(dot)
            -- a dot = at least one switch on this tab is on
            function tab:_bump(dn) tab._on=math.max(0,tab._on+dn); dot.Visible=tab._on>0; if cat._bump then cat:_bump(dn) end end
            local page=new("ScrollingFrame",{Visible=false,BackgroundTransparency=1,BorderSizePixel=0,Size=UDim2.fromScale(1,1),CanvasSize=UDim2.new(),AutomaticCanvasSize=Enum.AutomaticSize.Y,ScrollBarThickness=3,ScrollBarImageColor3=C.off,ScrollingDirection=Enum.ScrollingDirection.Y},pages)
            pad(page,12,14,14,12); vlist(page,10)
            local top=new("Frame",{LayoutOrder=1,BackgroundTransparency=1,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y},page); vlist(top,10)
            local cols=new("Frame",{LayoutOrder=2,BackgroundTransparency=1,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y},page); hlist(cols,10).VerticalAlignment=Enum.VerticalAlignment.Top
            local colL=new("Frame",{LayoutOrder=1,BackgroundTransparency=1,Size=UDim2.new(.5,-5,0,0),AutomaticSize=Enum.AutomaticSize.Y},cols); vlist(colL,10)
            local colR=new("Frame",{LayoutOrder=2,BackgroundTransparency=1,Size=UDim2.new(.5,-5,0,0),AutomaticSize=Enum.AutomaticSize.Y},cols); vlist(colR,10)
            tab._page=page; tab._top=top; tab._cols={Left=colL,Right=colR,n={Left=0,Right=0}}
            -- v4.7.42 (user 04:38 "lay them out evenly"): when the tab is shown, cards are dealt in their order to whichever
            -- column is shorter, so one column no longer runs far below the other. Folding a card does not move cards
            -- around under the pointer; the next time the tab opens they are dealt again.
            tab._cards={}
            function tab:_balance()
                local hs,any={},false
                for i,c in ipairs(tab._cards) do local h=0; pcall(function() h=c.card.AbsoluteSize.Y end); hs[i]=h; if h>0 then any=true end end
                if not any then return end
                local tot={Left=0,Right=0}
                for i,c in ipairs(tab._cards) do
                    local side=c.side
                    if tot.Left+1<tot.Right then side="Left" elseif tot.Right+1<tot.Left then side="Right" end
                    if c.card.Parent~=tab._cols[side] then pcall(function() c.card.Parent=tab._cols[side] end) end
                    tot[side]=tot[side]+hs[i]+10
                end
            end
            local active=false
            local function state(on)
                active=on
                fill.BackgroundTransparency=on and 0 or 1; pst.Transparency=on and .55 or 1
                pb.BackgroundTransparency=1
                ptx.TextColor3=on and C.text or C.sub; ptx.Font=on and FONTB or FONT
                pcall(function()
                    if DRAWN[ic] then DRAWN[ic](on and Color3.new(1,1,1) or C.sub)
                    elseif ic:IsA("ImageLabel") then ic.ImageColor3=on and Color3.new(1,1,1) or C.sub else ic.TextColor3=on and Color3.new(1,1,1) or C.sub end
                end)
            end
            paint(function() fill.BackgroundColor3=Lib.Accent; pst.Color=Lib.Accent; dot.BackgroundColor3=Lib.Accent end)
            tab._state=state
            state(false)
            function tab:_show()
                if W._closeList then pcall(W._closeList) end
                tipHide()
                local was=page.Visible
                for _,t in ipairs(W._tabs) do t._page.Visible=false; t._state(false) end
                page.Visible=true; state(true); cat._cur=tab
                setCrumb(tab.title)
                if not was then page.Position=UDim2.fromOffset(0,8); tween(page,.18,{Position=UDim2.fromOffset(0,0)})
                    task.defer(function() pcall(tab._balance) end); for _,d in ipairs({.1,.6}) do task.delay(d,function() if page.Visible then pcall(tab._balance) end end) end end
            end
            function tab:Select() tab:_show() end
            onClick(W._conns,pb,function() tab:_show() end)
            pcall(function()
                connect(W._conns,pb.MouseEnter,function() if not active then tween(pb,.12,{BackgroundTransparency=0}); ptx.TextColor3=C.text end end)
                connect(W._conns,pb.MouseLeave,function() if not active then tween(pb,.15,{BackgroundTransparency=1}); ptx.TextColor3=C.sub end end)
            end)
            W._tabs[#W._tabs+1]=tab
            local pathHead=(cat.title~="" and (cat.title.." › ") or "")..tab.title
            function tab:Section(so)
                local sec: any={}
                local colSide=so.Side
                if colSide~="Left" and colSide~="Right" then colSide=(tab._cols.n.Left<=tab._cols.n.Right) and "Left" or "Right" end
                tab._cols.n[colSide]=tab._cols.n[colSide]+1
                local card=new("Frame",{LayoutOrder=nextOrder(),Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y,BackgroundColor3=C.card,BorderSizePixel=0},tab._cols[colSide])
                corner(card,10); stroke(card,C.line); vlist(card,0)
                -- v4.7.42 (user 04:38 "the headings look alike, hard to see"): a taller head, a bigger white bold title,
                -- an accent bar before it, and a dot on the right while a switch in the card is on
                local head=new("Frame",{LayoutOrder=0,Size=UDim2.new(1,0,0,40),BackgroundColor3=C.hov,BackgroundTransparency=.55,BorderSizePixel=0},card)
                corner(head,10)
                local bar=new("Frame",{Size=UDim2.fromOffset(3,18),Position=UDim2.new(0,12,.5,0),AnchorPoint=Vector2.new(0,.5),BackgroundColor3=Lib.Accent,BorderSizePixel=0},head); corner(bar,2)
                local chev=chevron(head,C.sub,{Position=UDim2.new(1,-14,.5,0),AnchorPoint=Vector2.new(1,.5)})
                local secTitle=tostring(so.Title or "")
                label({Text=secTitle,Font=FONTB,TextSize=14,TextColor3=C.text,Position=UDim2.fromOffset(24,0),Size=UDim2.new(1,-60,1,0),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextYAlignment=Enum.TextYAlignment.Center,TextTruncate=Enum.TextTruncate.AtEnd},head)
                local onDot=new("Frame",{Visible=false,Size=UDim2.fromOffset(7,7),Position=UDim2.new(1,-34,.5,0),AnchorPoint=Vector2.new(.5,.5),BackgroundColor3=Lib.Accent,BorderSizePixel=0},head); corner(onDot)
                paint(function() bar.BackgroundColor3=Lib.Accent; onDot.BackgroundColor3=Lib.Accent end)
                sec._on=0
                function sec:_bump(dn) sec._on=math.max(0,sec._on+dn); onDot.Visible=sec._on>0; tab:_bump(dn) end
                tab._cards[#tab._cards+1]={card=card,side=colSide}
                local dv=new("Frame",{LayoutOrder=1,Size=UDim2.new(1,0,0,1),BackgroundTransparency=1},card)
                new("Frame",{Size=UDim2.new(1,-24,0,1),Position=UDim2.fromOffset(12,0),BackgroundColor3=C.div,BorderSizePixel=0},dv)
                local body=new("Frame",{LayoutOrder=2,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y,BackgroundTransparency=1},card)
                pad(body,6,8,10,8); vlist(body,2)
                local open=so.Opened~=false
                local first=true
                local function setOpen(v)
                    open=v; body.Visible=v; dv.Visible=v; sec._open=v
                    if first then chev:Dir(v and "down" or "right"); first=false else tween(chev.Frame,.16,{Rotation=v and 0 or -90}) end
                end
                setOpen(open)
                onClick(W._conns,clickable(head),function() setOpen(not open); if type(so.OnToggle)=="function" then pcall(so.OnToggle,open) end end)
                local n=0
                -- a flat row: no box, a faint highlight under the pointer
                local function row(h)
                    n=n+1
                    local r=new("Frame",{LayoutOrder=n,Size=UDim2.new(1,0,0,h or 0),AutomaticSize=Enum.AutomaticSize.Y,BackgroundColor3=C.hov,BackgroundTransparency=1,BorderSizePixel=0},body)
                    corner(r,6)
                    pcall(function()
                        connect(W._conns,r.MouseEnter,function() tween(r,.12,{BackgroundTransparency=.5}) end)
                        connect(W._conns,r.MouseLeave,function() tween(r,.15,{BackgroundTransparency=1}) end)
                    end)
                    return r
                end
                local function addSearch(o2,r)
                    W._search[#W._search+1]={text=string.lower(tostring(o2.Title or "").." "..tostring(o2.Desc or "").." "..tostring(o2._en or "")),title=tostring(o2.Title or ""),
                        path=pathHead.." › "..secTitle,row=r,tab=tab,open=setOpen}
                end
                -- the description of a control lives in the tooltip; :SetDesc changes the tooltip text
                local function tipStub(o2,target)
                    local d=new("TextLabel",{Visible=false,BackgroundTransparency=1,Text=tostring(o2.Desc or ""),Size=UDim2.fromOffset(0,0)},target)
                    DESC_SET[d]=function(t) d.Text=tostring(t or "") end
                    tipAttach(target,function() return d.Text end)
                    return d
                end
                -- a title on the left that wraps; the row grows with it (rightW = room kept for the control)
                local function leftTitle(r,o2,rightW,frac)
                    local t=label({Text=tostring(o2.Title or ""),TextSize=13,TextColor3=C.text,Position=UDim2.fromOffset(0,0),
                        Size=frac and UDim2.new(frac,-6,0,0) or UDim2.new(1,-(rightW or 0),0,0),ZIndex=(r.ZIndex or 1)+1},r)
                    return t
                end
                -- titled = the old stacked layout (title, then the control under it) for lists, grids and order lists
                local function titled(r,o2)
                    local box=new("Frame",{BackgroundTransparency=1,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y,ZIndex=(r.ZIndex or 1)+6},r)
                    pad(box,6,10,8,10); vlist(box,6)
                    local t=label({Text=tostring(o2.Title or ""),TextSize=13,TextColor3=C.text,LayoutOrder=1,Visible=tostring(o2.Title or "")~=""},box)
                    local d=tipStub(o2,t)
                    addSearch(o2,r)
                    return t,d,box
                end
                local function descSetter(el,d)
                    function el:SetDesc(t) if DESC_SET[d] then DESC_SET[d](t) else d.Text=tostring(t or "") end end
                end

                -- Paragraph: live status, the text stays inline (compact dark box)
                function sec:Paragraph(o2)
                    n=n+1
                    local r=new("Frame",{LayoutOrder=n,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y,BackgroundColor3=C.para,BorderSizePixel=0},body)
                    corner(r,6); pad(r,6,8,7,8); vlist(r,2)
                    local el: any={}
                    local t=label({LayoutOrder=1,Text=tostring(o2.Title or ""),TextSize=11,TextColor3=C.sub,Visible=tostring(o2.Title or "")~=""},r)
                    local d=label({LayoutOrder=2,Text=tostring(o2.Desc or ""),TextSize=12,TextColor3=C.text,Visible=tostring(o2.Desc or "")~=""},r)
                    DESC_SET[d]=function(x) d.Text=tostring(x or ""); d.Visible=d.Text~="" end
                    descSetter(el,d)
                    function el:SetTitle(x) t.Text=tostring(x or ""); t.Visible=t.Text~="" end
                    addSearch(o2,r)
                    return el
                end
                -- Button: full width, 28 px, text in the middle
                function sec:Button(o2)
                    local r=row(); local el: any={}
                    pad(r,2,0,2,0)
                    local b=new("Frame",{Size=UDim2.new(1,0,0,28),BackgroundColor3=C.field,BorderSizePixel=0,ClipsDescendants=true},r)
                    corner(b,7); local bst=stroke(b,C.fieldLine)
                    label({Text=tostring(o2.Title or ""),TextSize=12,Font=FONTB,TextColor3=C.text,TextXAlignment=Enum.TextXAlignment.Center,TextYAlignment=Enum.TextYAlignment.Center,
                        Size=UDim2.new(1,-16,1,0),Position=UDim2.fromOffset(8,0),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},b)
                    local d=tipStub(o2,b)
                    addSearch(o2,r)
                    descSetter(el,d)
                    local hit=clickable(b)
                    pcall(function()
                        connect(W._conns,hit.MouseEnter,function() bst.Color=Lib.Accent end)
                        connect(W._conns,hit.MouseLeave,function() bst.Color=C.fieldLine end)
                    end)
                    onClick(W._conns,hit,function()
                        ripple(b)
                        if o2.Callback then task.spawn(o2.Callback) end
                    end)
                    return el
                end
                -- Toggle: title left, a 34x18 capsule switch on the right
                function sec:Toggle(o2)
                    local r=row(30); local el: any={Value=o2.Value==true}
                    pad(r,7,10,7,10)
                    leftTitle(r,o2,48)
                    local track=new("Frame",{Size=UDim2.fromOffset(34,18),Position=UDim2.new(1,0,.5,0),AnchorPoint=Vector2.new(1,.5),BackgroundColor3=C.off,BorderSizePixel=0},r); corner(track)
                    local knob=new("Frame",{Size=UDim2.fromOffset(12,12),Position=UDim2.fromOffset(3,3),BackgroundColor3=C.sub,BorderSizePixel=0},track); corner(knob)
                    local tick=label({Text="✓",Font=FONTB,TextSize=9,TextColor3=Lib.Accent,TextXAlignment=Enum.TextXAlignment.Center,TextYAlignment=Enum.TextYAlignment.Center,Size=UDim2.fromScale(1,1),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,Visible=false},knob)
                    local function draw(anim)
                        local on=el.Value
                        local props={Position=on and UDim2.fromOffset(19,3) or UDim2.fromOffset(3,3),BackgroundColor3=on and Color3.new(1,1,1) or C.sub}
                        tick.Visible=on; tick.TextColor3=Lib.Accent
                        if anim then
                            pcall(function() TweenService:Create(knob,TweenInfo.new(.2,Enum.EasingStyle.Quad,Enum.EasingDirection.Out),props):Play() end)
                            tween(track,.15,{BackgroundColor3=on and Lib.Accent or C.off})
                        else knob.Position=props.Position; knob.BackgroundColor3=props.BackgroundColor3; track.BackgroundColor3=on and Lib.Accent or C.off end
                    end
                    paint(function() draw(false) end)
                    local d=tipStub(o2,r)
                    addSearch(o2,r)
                    descSetter(el,d)
                    local counted=false
                    local function count2() if el.Value~=counted then sec:_bump(el.Value and 1 or -1); counted=el.Value end end
                    count2()
                    function el:Set(v)
                        el.Value=v==true; draw(true); count2()
                        if o2.Callback then task.spawn(o2.Callback,el.Value) end
                    end
                    onClick(W._conns,clickable(r),function() el:Set(not el.Value) end)
                    if o2.Callback then pcall(o2.Callback,el.Value) end
                    return el
                end
                -- Slider: title + value on top, a thin bar under them
                function sec:Slider(o2)
                    local r=row(42); local el: any={}
                    pad(r,6,10,8,10); vlist(r,6)
                    local v0=o2.Value or {}
                    local mn,mx=tonumber(v0.Min) or 0,tonumber(v0.Max) or 100
                    local step=tonumber(o2.Step) or 1
                    el.Value=math.clamp(tonumber(v0.Default) or mn,mn,mx)
                    local topL=new("Frame",{LayoutOrder=1,BackgroundTransparency=1,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y},r)
                    leftTitle(topL,o2,64)
                    local val=label({Text="",TextSize=12,Font=FONTB,TextColor3=C.text,Position=UDim2.new(1,-60,0,0),Size=UDim2.fromOffset(60,16),AutomaticSize=Enum.AutomaticSize.None,TextXAlignment=Enum.TextXAlignment.Right,TextWrapped=false},topL)
                    local holder=new("Frame",{LayoutOrder=2,BackgroundTransparency=1,Size=UDim2.new(1,-6,0,14)},r)
                    local bar=new("Frame",{Size=UDim2.new(1,0,0,3),Position=UDim2.new(0,6,.5,0),AnchorPoint=Vector2.new(0,.5),BackgroundColor3=C.off,BorderSizePixel=0},holder); corner(bar)
                    local fillB=new("Frame",{Size=UDim2.fromScale(0,1),BackgroundColor3=Lib.Accent,BorderSizePixel=0},bar); corner(fillB)
                    local knob=new("Frame",{Size=UDim2.fromOffset(12,12),AnchorPoint=Vector2.new(.5,.5),Position=UDim2.fromScale(0,.5),BackgroundColor3=Color3.new(1,1,1),BorderSizePixel=0},bar); corner(knob)
                    paint(function() fillB.BackgroundColor3=Lib.Accent end)
                    local function fmt(x) if step<1 then return string.format("%.2f",x) end; return tostring(math.floor(x+.5)) end
                    local function draw()
                        local a=(mx>mn) and (el.Value-mn)/(mx-mn) or 0
                        fillB.Size=UDim2.fromScale(a,1); knob.Position=UDim2.fromScale(a,.5); val.Text=fmt(el.Value)
                    end
                    draw()
                    local function setFromX(x)
                        local a=math.clamp((x-bar.AbsolutePosition.X)/math.max(1,bar.AbsoluteSize.X),0,1)
                        local v=mn+a*(mx-mn); v=math.clamp(math.floor(v/step+.5)*step,mn,mx)
                        if v~=el.Value then el.Value=v; draw(); if o2.Callback then task.spawn(o2.Callback,v) end end
                    end
                    local dragging=false
                    local hit=clickable(holder)
                    connect(W._conns,hit.InputBegan,function(i)
                        if i.UserInputType==Enum.UserInputType.MouseButton1 or i.UserInputType==Enum.UserInputType.Touch then dragging=true; tween(knob,.1,{Size=UDim2.fromOffset(15,15)}); setFromX(i.Position.X) end
                    end)
                    connect(W._conns,UIS.InputChanged,function(i)
                        if dragging and (i.UserInputType==Enum.UserInputType.MouseMovement or i.UserInputType==Enum.UserInputType.Touch) then setFromX(i.Position.X) end
                    end)
                    connect(W._conns,UIS.InputEnded,function(i) if dragging and (i.UserInputType==Enum.UserInputType.MouseButton1 or i.UserInputType==Enum.UserInputType.Touch) then dragging=false; tween(knob,.12,{Size=UDim2.fromOffset(12,12)}) end end)
                    local d=tipStub(o2,r)
                    addSearch(o2,r)
                    descSetter(el,d)
                    function el:Set(v) el.Value=math.clamp(tonumber(v) or el.Value,mn,mx); draw(); if o2.Callback then task.spawn(o2.Callback,el.Value) end end
                    if o2.Callback then pcall(o2.Callback,el.Value) end
                    return el
                end
                -- Input: title left, the box right (small pill buttons on a line under it)
                function sec:Input(o2)
                    local r=row(); local el: any={}
                    pad(r,4,10,4,10); vlist(r,6)
                    local line=new("Frame",{LayoutOrder=1,BackgroundTransparency=1,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y},r)
                    local lt=leftTitle(line,o2,nil,.48)
                    lt.Position=UDim2.fromOffset(0,5)
                    local tbHolder=new("Frame",{Size=UDim2.new(.5,0,0,26),Position=UDim2.new(1,0,0,0),AnchorPoint=Vector2.new(1,0),BackgroundColor3=C.field,BorderSizePixel=0},line); corner(tbHolder,6); local st=stroke(tbHolder,C.fieldLine)
                    local tb=new("TextBox",{BackgroundTransparency=1,Size=UDim2.new(1,-16,1,0),Position=UDim2.fromOffset(8,0),Font=o2.Mono and Enum.Font.Code or FONT,TextSize=12,TextColor3=C.text,PlaceholderColor3=C.dim,
                        PlaceholderText=tostring(o2.Placeholder or ""),Text=tostring(o2.Value or ""),ClearTextOnFocus=o2.ClearOnFocus==true,TextXAlignment=Enum.TextXAlignment.Left,TextTruncate=Enum.TextTruncate.AtEnd},tbHolder)
                    connect(W._conns,tb.Focused,function() st.Color=Lib.Accent end)
                    connect(W._conns,tb.FocusLost,function() st.Color=C.fieldLine; if o2.Callback then task.spawn(o2.Callback,tb.Text) end end)
                    if type(o2.Buttons)=="table" and #o2.Buttons>0 then
                        local bar=new("Frame",{LayoutOrder=2,BackgroundTransparency=1,Size=UDim2.new(1,0,0,24)},r)
                        local lay=hlist(bar,6); pcall(function() lay.Wraps=true end); lay.HorizontalAlignment=Enum.HorizontalAlignment.Right
                        for i,bo in ipairs(o2.Buttons) do
                            local prim=bo.Primary==true
                            local b=new("TextButton",{LayoutOrder=i,Size=UDim2.fromOffset(0,24),AutomaticSize=Enum.AutomaticSize.X,BackgroundColor3=prim and Lib.Accent or C.field,AutoButtonColor=true,
                                Text=tostring(bo.Text or ""),Font=FONTB,TextSize=11,TextColor3=prim and Color3.new(1,1,1) or C.text,BorderSizePixel=0,TextWrapped=false,ZIndex=(r.ZIndex or 1)+8},bar)
                            corner(b,6); pad(b,0,10,0,10); if not prim then stroke(b,C.fieldLine) end
                            if prim then paint(function() b.BackgroundColor3=Lib.Accent end) end
                            onClick(W._conns,b,function() ripple(b); if bo.Callback then task.spawn(bo.Callback,el) end end)
                        end
                    end
                    local d=tipStub(o2,lt)
                    addSearch(o2,r)
                    descSetter(el,d)
                    function el:Set(t) tb.Text=tostring(t or "") end
                    function el:Get() return tb.Text end
                    function el:Focus() pcall(function() tb:CaptureFocus() end) end
                    return el
                end
                -- Stats: a row of number cards (coloured line on top, coloured number, small line under it); el:Update(tiles)
                function sec:Stats(o2)
                    local holder=new("Frame",{LayoutOrder=0,Size=UDim2.new(1,0,0,58),BackgroundTransparency=1},body)
                    n=n+1; holder.LayoutOrder=n
                    local nT=math.clamp(tonumber(o2.Count) or #(o2.Tiles or {}) or 3,1,4)
                    new("UIGridLayout",{CellSize=UDim2.new(1/nT,-6*(nT-1)/nT,1,0),CellPadding=UDim2.fromOffset(6,0),SortOrder=Enum.SortOrder.LayoutOrder},holder)
                    local tiles={}
                    for i=1,nT do
                        local t=new("Frame",{LayoutOrder=i,BackgroundColor3=C.para,BorderSizePixel=0,ClipsDescendants=true},holder); corner(t,8); local tst=stroke(t,C.line)
                        local tint=new("Frame",{Size=UDim2.fromScale(1,1),BackgroundColor3=C.para,BackgroundTransparency=.9,BorderSizePixel=0},t)
                        pcall(function() new("UIGradient",{Rotation=90,Transparency=NumberSequence.new(0,1)},tint) end)
                        local topb=new("Frame",{Size=UDim2.new(1,-20,0,2),Position=UDim2.fromOffset(10,0),BackgroundColor3=C.line,BorderSizePixel=0},t)
                        local a=label({Text="",TextSize=10,TextColor3=C.sub,Position=UDim2.fromOffset(9,7),Size=UDim2.new(1,-14,0,13),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},t)
                        local b=label({Text="",Font=FONTB,TextSize=17,Position=UDim2.fromOffset(9,21),Size=UDim2.new(1,-14,0,20),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},t)
                        local c=label({Text="",TextSize=10,TextColor3=C.mint,Position=UDim2.fromOffset(9,41),Size=UDim2.new(1,-14,0,12),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},t)
                        tiles[i]={t=t,st=tst,tint=tint,top=topb,a=a,b=b,c=c}
                    end
                    local el: any={}
                    function el:Update(list)
                        for i,tl in ipairs(tiles) do
                            local src=(type(list)=="table" and list[i]) or {}
                            local col=src[3] or Lib.Accent
                            tl.a.Text=tostring(src[1] or ""); tl.b.Text=tostring(src[2] or ""); tl.c.Text=tostring(src[4] or "")
                            tl.b.TextColor3=col; tl.top.BackgroundColor3=col; tl.tint.BackgroundColor3=col
                            pcall(function() tl.st.Color=col; tl.st.Transparency=.7 end)
                        end
                    end
                    el:Update(o2.Tiles)
                    return el
                end
                -- OrderList: an ordered list with a number badge and up / down buttons; Callback(newOrder); el:Refresh(items)
                function sec:OrderList(o2)
                    local r=row(); local el: any={Items={}}
                    local _,d,box=titled(r,o2)
                    local list=new("Frame",{LayoutOrder=4,BackgroundTransparency=1,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y},box); vlist(list,4)
                    local rows={}
                    local draw
                    local function move(i,dir)
                        local j=i+dir
                        if j<1 or j>#el.Items then return end
                        el.Items[i],el.Items[j]=el.Items[j],el.Items[i]
                        draw()
                        local ids={}; for _,it in ipairs(el.Items) do ids[#ids+1]=it.id end
                        if o2.Callback then task.spawn(o2.Callback,ids) end
                    end
                    local function arrowBtn(parent,x,dir,i)
                        local b=new("TextButton",{Size=UDim2.fromOffset(24,24),Position=UDim2.new(1,x,.5,0),AnchorPoint=Vector2.new(0,.5),BackgroundColor3=C.field,AutoButtonColor=true,Text="",BorderSizePixel=0,ZIndex=(r.ZIndex or 1)+8},parent)
                        corner(b,6); stroke(b,C.fieldLine)
                        local ch=chevron(b,C.sub,{Position=UDim2.fromScale(.5,.5),AnchorPoint=Vector2.new(.5,.5)}); ch:Dir(dir)
                        pcall(function() ch.Frame.ZIndex=(r.ZIndex or 1)+9 end)
                        onClick(W._conns,b,function() move(i,dir=="up" and -1 or 1) end)
                        return b
                    end
                    function draw()
                        for _,x in ipairs(rows) do pcall(function() x:Destroy() end) end
                        rows={}
                        if #el.Items==0 then
                            rows[1]=label({LayoutOrder=1,Text=tostring(o2.EmptyText or "—"),TextSize=12,TextColor3=C.sub},list)
                            return
                        end
                        for i,it in ipairs(el.Items) do
                            local col=ICON_PAL[(i-1)%#ICON_PAL+1]()
                            local rr=new("Frame",{LayoutOrder=i,Size=UDim2.new(1,0,0,42),BackgroundColor3=C.para,BorderSizePixel=0},list); corner(rr,8); stroke(rr,C.line)
                            local badge2=new("Frame",{Size=UDim2.fromOffset(24,24),Position=UDim2.new(0,9,.5,0),AnchorPoint=Vector2.new(0,.5),BackgroundColor3=C.card2,BorderSizePixel=0},rr); corner(badge2,6)
                            local bst=stroke(badge2,col); pcall(function() bst.Transparency=.4 end)
                            label({Text=tostring(i),Font=FONTB,TextSize=11,TextColor3=col,TextXAlignment=Enum.TextXAlignment.Center,TextYAlignment=Enum.TextYAlignment.Center,Size=UDim2.fromScale(1,1),AutomaticSize=Enum.AutomaticSize.None},badge2)
                            local lx=42 -- v4.7.0: an item can carry its game icon (raid cards), drawn after the number
                            if type(it.icon)=="string" and it.icon~="" then new("ImageLabel",{BackgroundTransparency=1,Image=it.icon,Size=UDim2.fromOffset(24,24),Position=UDim2.new(0,40,.5,0),AnchorPoint=Vector2.new(0,.5)},rr); lx=72 end
                            label({Text=tostring(it.label or it.id),Font=FONTB,TextSize=12,Position=UDim2.fromOffset(lx,it.sub and 5 or 0),Size=UDim2.new(1,-66-lx,0,it.sub and 17 or 42),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd,TextYAlignment=it.sub and Enum.TextYAlignment.Top or Enum.TextYAlignment.Center},rr)
                            if it.sub then label({Text=tostring(it.sub),TextSize=10,TextColor3=C.sub,Position=UDim2.fromOffset(lx,23),Size=UDim2.new(1,-66-lx,0,13),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},rr) end
                            arrowBtn(rr,-62,"up",i); arrowBtn(rr,-32,"down",i)
                            rows[#rows+1]=rr
                        end
                    end
                    function el:Refresh(items)
                        el.Items={}
                        for _,it in ipairs(type(items)=="table" and items or {}) do
                            if type(it)=="table" and it.id~=nil then el.Items[#el.Items+1]=it elseif type(it)=="string" then el.Items[#el.Items+1]={id=it,label=it} end
                        end
                        draw()
                    end
                    el:Refresh(o2.Items)
                    descSetter(el,d)
                    return el
                end
                -- Dropdown: one row - title left, the picker right; the list opens under the row
                function sec:Dropdown(o2)
                    local r=row(); local el: any={Values={},Multi=o2.Multi==true}
                    pad(r,3,10,3,10); vlist(r,4)
                    local line=new("Frame",{LayoutOrder=1,BackgroundTransparency=1,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y},r)
                    local lt=leftTitle(line,o2,nil,.48)
                    lt.Position=UDim2.fromOffset(0,7)
                    local btn2=new("TextButton",{Size=UDim2.new(.5,0,0,26),Position=UDim2.new(1,0,0,3),AnchorPoint=Vector2.new(1,0),BackgroundColor3=C.field,AutoButtonColor=false,Text="",BorderSizePixel=0},line); corner(btn2,6); local bst=stroke(btn2,C.fieldLine)
                    local cur=label({Text="",TextSize=12,Position=UDim2.fromOffset(9,0),Size=UDim2.new(1,-30,1,0),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextYAlignment=Enum.TextYAlignment.Center,TextTruncate=Enum.TextTruncate.AtEnd},btn2)
                    local arr=chevron(btn2,C.sub,{Position=UDim2.new(1,-20,.5,0),AnchorPoint=Vector2.new(0,.5)})
                    local listF=new("Frame",{LayoutOrder=2,Visible=false,Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y,BackgroundColor3=C.para,BorderSizePixel=0},r)
                    corner(listF,6); stroke(listF,C.fieldLine); pad(listF,4,4,4,4); vlist(listF,2)
                    local sel={} -- multi: set; single: sel[1]
                    local function value()
                        if el.Multi then local out={}; for _,v in ipairs(el.Values) do if sel[v] then out[#out+1]=v end end; return out end
                        return sel[1]
                    end
                    local function drawCur()
                        local v=value()
                        if el.Multi then local names={}; for _,x in ipairs(v) do names[#names+1]=Lib.Show(x) end; cur.Text=#names>0 and table.concat(names,", ") or "—" else cur.Text=v~=nil and Lib.Show(v) or "—" end
                    end
                    local optRows={}
                    local function drawOpts()
                        for _,o3 in ipairs(optRows) do pcall(function() o3:Destroy() end) end
                        optRows={}
                        for i,v in ipairs(el.Values) do
                            local on=el.Multi and sel[v] or (not el.Multi and sel[1]==v)
                            local b=new("TextButton",{LayoutOrder=i,Size=UDim2.new(1,0,0,28),BackgroundColor3=on and C.card2 or C.para,AutoButtonColor=true,Text="",BorderSizePixel=0},listF); corner(b,5)
                            label({Text=(on and "✓  " or "    ")..Lib.Show(v),TextSize=12,TextColor3=on and Lib.Accent or C.text,Position=UDim2.fromOffset(8,0),Size=UDim2.new(1,-16,1,0),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextYAlignment=Enum.TextYAlignment.Center,TextTruncate=Enum.TextTruncate.AtEnd},b)
                            optRows[#optRows+1]=b
                            onClick(nil,b,function() -- not kept in W._conns: the row is rebuilt on every open and its connection dies with it
                                if el.Multi then
                                    if sel[v] then sel[v]=nil else sel[v]=true end
                                else
                                    if sel[1]==v and o2.AllowNone then sel[1]=nil else sel[1]=v end
                                    listF.Visible=false; arr:Dir("down"); if W._openList==listF then W._openList=nil end
                                end
                                drawCur(); if listF.Visible then drawOpts() end
                                if o2.Callback then task.spawn(o2.Callback,value()) end
                            end)
                        end
                    end
                    local function closeList() listF.Visible=false; arr:Dir("down"); bst.Color=C.fieldLine; if W._openList==listF then W._openList=nil;W._closeList=nil end end
                    onClick(W._conns,btn2,function()
                        if listF.Visible then closeList(); return end
                        if W._closeList then pcall(W._closeList) end -- only one open list at a time
                        listF.Visible=true; arr:Dir("up"); bst.Color=Lib.Accent; drawOpts()
                        W._openList=listF; W._closeList=closeList
                    end)
                    local function setValues(vals)
                        el.Values={}
                        for _,v in ipairs(type(vals)=="table" and vals or {}) do el.Values[#el.Values+1]=v end
                    end
                    local function setSel(v)
                        sel={}
                        if el.Multi then for _,x in ipairs(type(v)=="table" and v or {}) do sel[x]=true end
                        elseif v~=nil then sel[1]=v end
                    end
                    setValues(o2.Values); setSel(o2.Value); drawCur()
                    local d=tipStub(o2,lt)
                    addSearch(o2,r)
                    descSetter(el,d)
                    function el:Refresh(vals)
                        setValues(vals)
                        local keep={}
                        for _,v in ipairs(el.Values) do keep[v]=true end
                        if el.Multi then for k in pairs(sel) do if not keep[k] then sel[k]=nil end end
                        elseif sel[1]~=nil and not keep[sel[1]] then sel[1]=nil end
                        drawCur(); if listF.Visible then drawOpts() end
                    end
                    function el:Select(v) setSel(v); drawCur(); if listF.Visible then drawOpts() end; if o2.Callback then task.spawn(o2.Callback,value()) end end
                    function el:Set(v) el:Select(v) end
                    if o2.Callback then pcall(o2.Callback,value()) end
                    return el
                end
                -- Grid: a searchable grid of choices with icons, group chips (e.g. rarity / world) and Select all / Clear.
                -- Items = {{id=, label=, sub=, icon="rbxassetid://..", color=Color3, group=}}; Value = list (Multi) or one id.
                function sec:Grid(o2)
                    local r=row(); local el: any={Multi=o2.Multi~=false,Items={}}
                    local _,d,box=titled(r,o2)
                    local count=label({Text="",Font=FONTB,TextSize=12,TextColor3=C.sub,Position=UDim2.new(1,-74,0,10),Size=UDim2.fromOffset(62,16),AutomaticSize=Enum.AutomaticSize.None,TextXAlignment=Enum.TextXAlignment.Right,TextWrapped=false},r)
                    local sb=new("Frame",{LayoutOrder=4,Size=UDim2.new(1,0,0,30),BackgroundColor3=C.bg,BorderSizePixel=0},box); corner(sb,8); stroke(sb,C.line)
                    local q=new("TextBox",{BackgroundTransparency=1,Size=UDim2.new(1,-20,1,0),Position=UDim2.fromOffset(10,0),Font=FONT,TextSize=12,TextColor3=C.text,PlaceholderColor3=C.dim,
                        PlaceholderText=tostring(o2.SearchText or "Search…"),Text="",ClearTextOnFocus=false,TextXAlignment=Enum.TextXAlignment.Left},sb)
                    local chips=new("ScrollingFrame",{LayoutOrder=5,BackgroundTransparency=1,BorderSizePixel=0,Size=UDim2.new(1,0,0,28),CanvasSize=UDim2.new(),AutomaticCanvasSize=Enum.AutomaticSize.X,ScrollBarThickness=0,ScrollingDirection=Enum.ScrollingDirection.X},box)
                    hlist(chips,6)
                    local tools=new("Frame",{LayoutOrder=6,BackgroundTransparency=1,Size=UDim2.new(1,0,0,18),Visible=el.Multi},box); hlist(tools,14)
                    local gridHost=new("ScrollingFrame",{LayoutOrder=7,BackgroundTransparency=1,BorderSizePixel=0,Size=UDim2.new(1,0,0,tonumber(o2.Height) or 196),CanvasSize=UDim2.new(),AutomaticCanvasSize=Enum.AutomaticSize.Y,ScrollBarThickness=3,ScrollBarImageColor3=C.off},box)
                    local COLS=tonumber(o2.Columns)==3 and 3 or 2
                    new("UIGridLayout",{CellSize=COLS==3 and UDim2.new(1/3,-6,0,58) or UDim2.new(.5,-4,0,46),CellPadding=UDim2.fromOffset(8,8),SortOrder=Enum.SortOrder.LayoutOrder},gridHost)
                    local sel,group,cells,cellPaint={},nil,{},{}
                    local function recount() local n2=0; for _,it in ipairs(el.Items) do if sel[it.id] then n2=n2+1 end end; count.Text=("%d / %d"):format(n2,#el.Items) end
                    local function value()
                        if el.Multi then local out={}; for _,it in ipairs(el.Items) do if sel[it.id] then out[#out+1]=it.id end end; return out end
                        for _,it in ipairs(el.Items) do if sel[it.id] then return it.id end end
                        return nil
                    end
                    local function fire() if o2.Callback then task.spawn(o2.Callback,value()) end end
                    local draw
                    local function chip(txt,g)
                        local on=group==g
                        local gc=g~=nil and type(o2.GroupColors)=="table" and o2.GroupColors[g] or nil -- rarity colour (Mythic green, Legendary gold...)
                        local b=new("TextButton",{Size=UDim2.fromOffset(0,26),AutomaticSize=Enum.AutomaticSize.X,BackgroundColor3=on and C.card or C.bg,AutoButtonColor=false,Text="",BorderSizePixel=0},chips)
                        corner(b); pad(b,0,12,0,12); local st=stroke(b,on and (gc or Lib.Accent) or (gc and gc:Lerp(C.bg,.55)) or C.line)
                        label({Text=txt,Font=FONTB,TextSize=11,TextColor3=gc or (on and C.text or C.sub),Size=UDim2.fromOffset(0,26),AutomaticSize=Enum.AutomaticSize.X,TextWrapped=false,TextYAlignment=Enum.TextYAlignment.Center},b)
                        onClick(nil,b,function() if group==g then group=nil else group=g end; draw() end)
                        return st
                    end
                    function draw()
                        for _,c in ipairs(chips:GetChildren()) do if c:IsA("TextButton") then c:Destroy() end end
                        for _,c in ipairs(cells) do pcall(function() c:Destroy() end) end
                        cells={}; cellPaint={}
                        local groups,seen={},{}
                        for _,it in ipairs(el.Items) do if it.group and not seen[it.group] then seen[it.group]=true; groups[#groups+1]=it.group end end
                        if #groups>1 then chip(o2.AllText or "All",nil); for _,g in ipairs(groups) do chip(tostring(g),g) end end
                        chips.Visible=#groups>1
                        local text=string.lower(q.Text)
                        local nSel,i=0,0
                        for _,it in ipairs(el.Items) do
                            if sel[it.id] then nSel=nSel+1 end
                            local show=(group==nil or it.group==group) and (text=="" or string.find(string.lower(tostring(it.label or it.id)),text,1,true)~=nil)
                            if show then
                                i=i+1
                                local c=new("TextButton",{LayoutOrder=i,BackgroundColor3=C.bg,AutoButtonColor=false,Text="",BorderSizePixel=0,ClipsDescendants=true},gridHost)
                                corner(c,10); local cst=stroke(c,C.line)
                                local rc=it.labelColor or it.subColor or it.color -- rarity colour tints the card (design E)
                                if rc then local tn=new("Frame",{Size=UDim2.fromScale(1,1),BackgroundColor3=rc,BackgroundTransparency=.9,BorderSizePixel=0},c); pcall(function() new("UIGradient",{Rotation=90,Transparency=NumberSequence.new(.2,1)},tn) end) end
                                local cb=new("Frame",{Size=UDim2.fromOffset(16,16),Position=COLS==3 and UDim2.new(1,-20,0,4) or UDim2.new(0,8,.5,0),AnchorPoint=COLS==3 and Vector2.new(0,0) or Vector2.new(0,.5),BackgroundColor3=C.card2,BorderSizePixel=0,ZIndex=3},c); corner(cb,4)
                                local tick=label({Text="✓",Font=FONTB,TextSize=12,TextColor3=C.dark,TextXAlignment=Enum.TextXAlignment.Center,TextYAlignment=Enum.TextYAlignment.Center,Size=UDim2.fromScale(1,1),AutomaticSize=Enum.AutomaticSize.None,Visible=false},cb)
                                -- one cell repaints itself on a click (redrawing every cell made big lists stutter)
                                local function paintCell()
                                    local on=sel[it.id]==true
                                    c.BackgroundColor3=on and C.card or C.bg; cst.Color=on and Lib.Accent or (rc or C.line)
                                    pcall(function() cst.Transparency=(on or not rc) and 0 or .55 end)
                                    if COLS==3 then cb.Visible=on end
                                    cb.BackgroundColor3=on and Lib.Accent or C.card2; tick.Visible=on
                                end
                                paintCell(); cellPaint[it.id]=paintCell
                                pcall(function()
                                    connect(nil,c.MouseEnter,function() if not sel[it.id] then cst.Color=C.dim end end)
                                    connect(nil,c.MouseLeave,function() if not sel[it.id] then cst.Color=rc or C.line end end)
                                end)
                                if COLS==3 then
                                    -- 3 columns: icon tile, name on up to 2 lines, rarity line under it
                                    local tile=new("Frame",{Size=UDim2.fromOffset(30,30),Position=UDim2.new(0,8,.5,0),AnchorPoint=Vector2.new(0,.5),BackgroundColor3=C.dark,BorderSizePixel=0,ZIndex=2},c); corner(tile,8)
                                    if it.icon then icon(tile,it.icon,24,{Position=UDim2.fromScale(.5,.5),AnchorPoint=Vector2.new(.5,.5),Letter=it.label,ZIndex=3})
                                    else label({Text=firstChar(it.label or it.id),Font=FONTB,TextSize=14,TextColor3=rc or C.sub,TextXAlignment=Enum.TextXAlignment.Center,TextYAlignment=Enum.TextYAlignment.Center,Size=UDim2.fromScale(1,1),AutomaticSize=Enum.AutomaticSize.None,ZIndex=3},tile) end
                                    label({Text=tostring(it.label or it.id),Font=FONTB,TextSize=12,TextColor3=C.text,Position=UDim2.fromOffset(44,6),Size=UDim2.new(1,-50,0,it.sub and 30 or 46),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=true,TextTruncate=Enum.TextTruncate.AtEnd,TextYAlignment=it.sub and Enum.TextYAlignment.Top or Enum.TextYAlignment.Center,ZIndex=2},c)
                                    if it.sub then label({Text="● "..tostring(it.sub),Font=FONT,TextSize=10,TextColor3=it.subColor or it.labelColor or C.sub,Position=UDim2.fromOffset(44,38),Size=UDim2.new(1,-50,0,14),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd,ZIndex=2},c) end
                                else
                                if it.icon then icon(c,it.icon,26,{Position=UDim2.new(0,30,.5,0),AnchorPoint=Vector2.new(0,.5)})
                                elseif it.color then local dt=new("Frame",{Size=UDim2.fromOffset(10,10),Position=UDim2.new(0,36,.5,0),AnchorPoint=Vector2.new(0,.5),BackgroundColor3=it.color,BorderSizePixel=0},c); corner(dt) end
                                local x=(it.icon or it.color) and 62 or 32
                                label({Text=tostring(it.label or it.id),Font=FONTB,TextSize=12,TextColor3=it.labelColor or C.text,Position=UDim2.fromOffset(x,it.sub and 6 or 0),Size=UDim2.new(1,-x-6,0,it.sub and 18 or 46),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd,TextYAlignment=it.sub and Enum.TextYAlignment.Top or Enum.TextYAlignment.Center},c)
                                if it.sub then label({Text=tostring(it.sub),Font=it.subColor and FONTB or FONT,TextSize=10,TextColor3=it.subColor or C.sub,Position=UDim2.fromOffset(x,24),Size=UDim2.new(1,-x-6,0,14),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},c) end
                                end
                                onClick(nil,c,function()
                                    if el.Multi then if sel[it.id] then sel[it.id]=nil else sel[it.id]=true end
                                    else local was=sel[it.id]; sel={}; if not (was and o2.AllowNone) then sel[it.id]=true end; for _,pf in pairs(cellPaint) do pf() end end
                                    paintCell(); recount(); fire()
                                end)
                                cells[#cells+1]=c
                            end
                        end
                        count.Text=("%d / %d"):format(nSel,#el.Items)
                    end
                    if el.Multi then
                        local all=new("TextButton",{LayoutOrder=1,BackgroundTransparency=1,Size=UDim2.fromOffset(0,18),AutomaticSize=Enum.AutomaticSize.X,Text=tostring(o2.AllPickText or "Select all"),Font=FONTB,TextSize=12,TextColor3=C.sub},tools)
                        local clr=new("TextButton",{LayoutOrder=2,BackgroundTransparency=1,Size=UDim2.fromOffset(0,18),AutomaticSize=Enum.AutomaticSize.X,Text=tostring(o2.ClearText or "Clear"),Font=FONTB,TextSize=12,TextColor3=C.sub},tools)
                        onClick(W._conns,all,function()
                            local text=string.lower(q.Text)
                            for _,it in ipairs(el.Items) do if (group==nil or it.group==group) and (text=="" or string.find(string.lower(tostring(it.label or it.id)),text,1,true)) then sel[it.id]=true end end
                            draw(); fire()
                        end)
                        onClick(W._conns,clr,function() sel={}; draw(); fire() end)
                    end
                    connect(W._conns,q:GetPropertyChangedSignal("Text"),function() draw() end)
                    local function setItems(items)
                        el.Items={}
                        for _,it in ipairs(type(items)=="table" and items or {}) do if type(it)=="table" and it.id~=nil then el.Items[#el.Items+1]=it end end
                    end
                    local function setSel(v)
                        sel={}
                        if type(v)=="table" then for _,x in ipairs(v) do sel[x]=true end elseif v~=nil then sel[v]=true end
                    end
                    setItems(o2.Items); setSel(o2.Value); draw()
                    descSetter(el,d)
                    function el:Refresh(items) setItems(items); local keep={}; for _,it in ipairs(el.Items) do keep[it.id]=true end; for k in pairs(sel) do if not keep[k] then sel[k]=nil end end; draw() end
                    function el:Select(v) setSel(v); draw(); fire() end
                    function el:Set(v) el:Select(v) end
                    if o2.Callback then pcall(o2.Callback,value()) end
                    return el
                end
                return sec
            end


            -- home hero card: what the hub is doing now, stage track, three numbers
            function tab:Dashboard()
                local dsh: any={}
                local card=new("Frame",{LayoutOrder=nextOrder(),Size=UDim2.new(1,0,0,0),AutomaticSize=Enum.AutomaticSize.Y,BackgroundColor3=C.card2,BorderSizePixel=0},tab._top)
                corner(card,10); stroke(card,C.line); pad(card,14,16,14,16); vlist(card,12)
                pcall(function() new("UIGradient",{Rotation=135,Color=ColorSequence.new(Color3.fromHex("#17171D"),Color3.fromHex("#111116"))},card) end)
                local top=new("Frame",{LayoutOrder=1,BackgroundTransparency=1,Size=UDim2.new(1,0,0,96)},card)
                local bigBox=new("Frame",{Size=UDim2.fromOffset(96,96),BackgroundColor3=C.bg,BorderSizePixel=0},top); corner(bigBox,18)
                local bigSt=stroke(bigBox,Lib.Accent,2)
                local big=label({Text="—",Font=FONTB,TextSize=30,TextXAlignment=Enum.TextXAlignment.Center,TextYAlignment=Enum.TextYAlignment.Center,Size=UDim2.new(1,0,0,60),Position=UDim2.fromOffset(0,8),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false},bigBox)
                local small=label({Text="",TextSize=11,TextColor3=C.sub,TextXAlignment=Enum.TextXAlignment.Center,Size=UDim2.new(1,0,0,14),Position=UDim2.fromOffset(0,66),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false},bigBox)
                local info=new("Frame",{BackgroundTransparency=1,Size=UDim2.new(1,-114,1,0),Position=UDim2.fromOffset(114,0)},top); vlist(info,4)
                local kicker=label({LayoutOrder=1,Text="",Font=FONTB,TextSize=12,TextColor3=Lib.Accent,TextWrapped=false},info)
                local title=label({LayoutOrder=2,Text="",Font=FONTB,TextSize=20,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},info)
                local line2=label({LayoutOrder=3,Text="",TextSize=12,TextColor3=C.sub,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},info)
                local track=new("Frame",{LayoutOrder=4,BackgroundTransparency=1,Size=UDim2.new(1,0,0,40)},info)
                paint(function() kicker.TextColor3=Lib.Accent; bigSt.Color=Lib.Accent end)
                local stats=new("Frame",{LayoutOrder=2,BackgroundTransparency=1,Size=UDim2.new(1,0,0,78)},card)
                local NT=4
                new("UIGridLayout",{CellSize=UDim2.new(1/NT,-9,1,0),CellPadding=UDim2.fromOffset(12,0),SortOrder=Enum.SortOrder.LayoutOrder},stats)
                local tiles={}
                for i=1,NT do
                    -- design E number card: coloured line on top, a faint wash of the same colour, coloured number, small line under it
                    local t=new("Frame",{LayoutOrder=i,BackgroundColor3=C.bg,BorderSizePixel=0,ClipsDescendants=true},stats); corner(t,12)
                    local tst=stroke(t,C.line)
                    local tint=new("Frame",{Size=UDim2.fromScale(1,1),BackgroundColor3=C.bg,BackgroundTransparency=.88,BorderSizePixel=0},t)
                    pcall(function() new("UIGradient",{Rotation=90,Transparency=NumberSequence.new(0,1)},tint) end)
                    local topb=new("Frame",{Size=UDim2.new(1,-24,0,2),Position=UDim2.fromOffset(12,0),BackgroundColor3=C.line,BorderSizePixel=0},t)
                    local inner=new("Frame",{BackgroundTransparency=1,Size=UDim2.fromScale(1,1)},t); pad(inner,10,12,8,12); vlist(inner,1)
                    local a=label({LayoutOrder=1,Text="",TextSize=11,TextColor3=C.sub,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},inner)
                    local b=label({LayoutOrder=2,Text="",Font=FONTB,TextSize=20,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},inner)
                    local c=label({LayoutOrder=3,Text="",TextSize=10,TextColor3=C.mint,TextWrapped=false,TextTruncate=Enum.TextTruncate.AtEnd},inner)
                    local bg=new("Frame",{LayoutOrder=4,Size=UDim2.new(1,0,0,4),BackgroundColor3=C.off,BorderSizePixel=0,Visible=false},inner); corner(bg)
                    local fl=new("Frame",{Size=UDim2.fromScale(0,1),BackgroundColor3=C.amber,BorderSizePixel=0},bg); corner(fl)
                    tiles[i]={t=t,st=tst,tint=tint,top=topb,a=a,b=b,c=c,bar=bg,fill=fl}
                end
                -- hold-to-stop (design E): a red button in the hero card; keep pressing until the bar is full
                local holdBtn,holdFill=nil,nil
                function dsh:SetHold(ho)
                    if holdBtn or type(ho)~="table" then return end
                    local hold=math.clamp(tonumber(ho.Hold) or 1.2,0.3,5)
                    holdBtn=new("TextButton",{Size=UDim2.fromOffset(150,40),Position=UDim2.new(1,0,0,0),AnchorPoint=Vector2.new(1,0),BackgroundColor3=C.danger,AutoButtonColor=false,Text="",BorderSizePixel=0,ClipsDescendants=true,ZIndex=5},top)
                    corner(holdBtn,10)
                    holdFill=new("Frame",{Size=UDim2.fromScale(0,1),BackgroundColor3=Color3.new(1,1,1),BackgroundTransparency=.72,BorderSizePixel=0,ZIndex=6},holdBtn)
                    label({Text=tostring(ho.Text or "Hold: stop all"),Font=FONTB,TextSize=13,TextColor3=Color3.new(1,1,1),TextXAlignment=Enum.TextXAlignment.Center,TextYAlignment=Enum.TextYAlignment.Center,Size=UDim2.fromScale(1,1),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=true,ZIndex=7},holdBtn)
                    info.Size=UDim2.new(1,-114-160,1,0)
                    local token=0
                    local function down()
                        token=token+1; local my=token; local t0=os.clock()
                        task.spawn(function()
                            while my==token and holdBtn and holdBtn.Parent do
                                local f=(os.clock()-t0)/hold
                                holdFill.Size=UDim2.fromScale(math.clamp(f,0,1),1)
                                if f>=1 then token=token+1; holdFill.Size=UDim2.fromScale(0,1); if ho.Callback then task.spawn(ho.Callback) end; return end
                                task.wait(1/30)
                            end
                        end)
                    end
                    local function up() token=token+1; if holdFill then tween(holdFill,.15,{Size=UDim2.fromScale(0,1)}) end end
                    connect(W._conns,holdBtn.InputBegan,function(i) if i.UserInputType==Enum.UserInputType.MouseButton1 or i.UserInputType==Enum.UserInputType.Touch then down() end end)
                    connect(W._conns,holdBtn.InputEnded,function(i) if i.UserInputType==Enum.UserInputType.MouseButton1 or i.UserInputType==Enum.UserInputType.Touch then up() end end)
                    pcall(function() connect(W._conns,holdBtn.MouseLeave,up) end)
                end
                local nodes,lastKey={},nil
                local pulse=nil
                local function buildTrack(done,total)
                    for _,x in ipairs(nodes) do pcall(function() x:Destroy() end) end
                    nodes={}; pulse=nil
                    if not total or total<2 then return end
                    for i=1,total do
                        local isBoss,isDone,isCur=i==total,i<=done,i==done+1
                        local x=(i-1)/(total-1)
                        if i<total then
                            local ln=new("Frame",{Size=UDim2.new(1/(total-1),-26,0,3),Position=UDim2.new(x,13,0,11),BackgroundColor3=i<=done and Lib.Accent or C.off,BorderSizePixel=0},track)
                            nodes[#nodes+1]=ln
                        end
                        local disc=new("Frame",{Size=UDim2.fromOffset(24,24),Position=UDim2.new(x,0,0,0),AnchorPoint=Vector2.new(x,0),BackgroundColor3=isBoss and Color3.fromHex("#2A1F08") or (isDone and Lib.Accent or C.card),BorderSizePixel=0},track)
                        corner(disc)
                        local st=stroke(disc,isBoss and C.amber or (isDone and Lib.Accent or C.off),2)
                        label({Text=isBoss and "☠" or (isDone and "✓" or tostring(i)),Font=FONTB,TextSize=12,TextColor3=isBoss and C.amber or (isDone and C.dark or C.sub),
                            TextXAlignment=Enum.TextXAlignment.Center,TextYAlignment=Enum.TextYAlignment.Center,Size=UDim2.fromScale(1,1),AutomaticSize=Enum.AutomaticSize.None},disc)
                        label({Text=isBoss and "Boss" or ("Stage "..i),Font=FONTB,TextSize=10,TextColor3=isBoss and C.amber or (isDone and Lib.Accent or C.sub),TextXAlignment=Enum.TextXAlignment.Center,
                            Size=UDim2.fromOffset(60,12),Position=UDim2.new(.5,0,1,3),AnchorPoint=Vector2.new(.5,0),AutomaticSize=Enum.AutomaticSize.None,TextWrapped=false},disc)
                        nodes[#nodes+1]=disc
                        if isBoss and isCur then pulse=st end
                    end
                end
                task.spawn(function()
                    while card.Parent do
                        if pulse then tween(pulse,.7,{Thickness=4}); task.wait(.75); if pulse then tween(pulse,.7,{Thickness=2}) end; task.wait(.75) else task.wait(.5) end
                    end
                end)
                -- data: {kicker,title,line,big,small,done,total,tiles={{label,value,color,pct}}}
                function dsh:Update(dt)
                    if type(dt)~="table" then return end
                    kicker.Text=tostring(dt.kicker or ""); title.Text=tostring(dt.title or ""); line2.Text=tostring(dt.line or "")
                    big.Text=tostring(dt.big or "—"); small.Text=tostring(dt.small or "")
                    local key=tostring(dt.done).."/"..tostring(dt.total).."/"..tostring(Lib.Accent)
                    if key~=lastKey then lastKey=key; buildTrack(tonumber(dt.done) or 0,tonumber(dt.total)); track.Visible=(tonumber(dt.total) or 0)>=2 end
                    local shown=0
                    for i=1,NT do if (dt.tiles or {})[i] then shown=i end end
                    for i=1,NT do
                        local t,src=tiles[i],(dt.tiles or {})[i] or {}
                        local col=src[3] or Lib.Accent
                        t.t.Visible=i<=math.max(shown,1)
                        t.a.Text=tostring(src[1] or ""); t.b.Text=tostring(src[2] or ""); t.c.Text=tostring(src[5] or "")
                        t.b.TextColor3=src[3] or C.text; t.top.BackgroundColor3=col; t.tint.BackgroundColor3=col
                        pcall(function() t.st.Color=col; t.st.Transparency=.6 end)
                        t.bar.Visible=src[4]~=nil
                        if src[4] then t.fill.Size=UDim2.fromScale(math.clamp(tonumber(src[4]) or 0,0,1),1); t.fill.BackgroundColor3=col end
                    end
                end
                return dsh
            end
            return tab
        end
        return W
    end
    return Lib
end
--[[NEKOUI-END]]

local Lib=nil
do
    local ok,lib=pcall(NekoUILib,{TweenService=game:GetService("TweenService"),UIS=game:GetService("UserInputService"),LP=LP,gethui=gethui,Thai=isTH()})
    if ok then Lib=lib else warn("[Tristan] window library failed: "..tostring(lib)) end
end
if not Lib then return end
local GAME_NAME="RollBrawl"
local Window=Lib:CreateWindow({Title="Tristan Hub",Author=GAME_NAME,Folder="TristanHub",Size=UDim2.fromOffset(900,560)})
pcall(function() Window:Tag({Title="v"..VERSION}) end)
pcall(function() Window:SetToggleKey(Enum.KeyCode[S.MenuKey] or Enum.KeyCode.RightControl) end)
HUB.Window=Window
function HUB.notify(title,content) pcall(function() Lib:Notify({Title=tostring(title),Content=tostring(content),Duration=5}) end) end
local UI={}
HUB.UI=UI
local function guard() return R.Ready and not R.Hydrating and R.Run end
R.BuildStep=""
local CUR_BUILD=nil
local function step(x) R.BuildStep=tostring(x); if CUR_BUILD then CUR_BUILD.step=tostring(x) end end
local function section(tab,title,side)
    step("section "..title)
    return tab:Section({Title=T(title),Side=side,Opened=S.Folded[title]~=true,OnToggle=function(open)
        if not guard() then return end
        S.Folded[title]=(open==false); save()
    end})
end
local function tog(sec,key,title,desc,after)
    step("switch "..title)
    local el
    el=sec:Toggle({Title=T(title),Desc=T(desc),Value=S[key]==true,Callback=function(v)
        -- v1.4.1: switching OFF always works (even while the hub is busy or still starting)
        if v~=true and S[key]==true and R.UIBuilt and not R.Hydrating then
            S[key]=false
            if after then pcall(after,false) end
            if R.Ready then save() end
            return
        end
        if not guard() then
            if el and R.UIBuilt and not R.Hydrating and not R.Ready and (v==true)~=(S[key]==true) then
                R.Hydrating=true; pcall(function() el:Set(S[key]==true) end); R.Hydrating=false
                if HUB.notify then HUB.notify("Tristan",L("still starting, try again in a moment","ฮับยังเริ่มไม่เสร็จ ลองใหม่อีกครู่")) end
            end
            return
        end
        S[key]=v==true
        if after then after(S[key]) end
        save()
    end})
    return el
end
local function slider(sec,key,title,desc,mn,mx,stp)
    step("slider "..title)
    local step=stp
    return sec:Slider({Title=T(title),Desc=T(desc or ""),Step=step or 1,Value={Min=mn,Max=mx,Default=S[key]},Callback=function(v)
        if not guard() then return end
        S[key]=tonumber(v) or S[key]; save()
    end})
end
-- a drop-down that shows names and stores ids
-- items = a list, or a function that reads the game (called again after the backend is ready; before that the saved value is
-- shown on its own so an empty list never writes over it)
R.Refreshers={}
local function pick(sec,key,title,desc,items,multi)
    step("list "..title)
    local names,toId,toName={},{},{}
    local function setItems(list)
        names,toId,toName={},{},{}
        for _,it in ipairs(list) do names[#names+1]=it[2]; toId[it[2]]=it[1]; toName[it[1]]=it[2] end
    end
    local function current()
        if multi then local cur={}; for _,id in ipairs(S[key]) do cur[#cur+1]=toName[id] or tostring(id) end; return cur end
        return toName[S[key]] or (S[key]~=nil and tostring(S[key]) or nil)
    end
    if type(items)=="function" then
        local first={}
        if multi then for _,id in ipairs(S[key]) do first[#first+1]={id,tostring(id)} end
        elseif S[key]~=nil then first[1]={S[key],tostring(S[key])} end
        setItems(first)
    else setItems(items) end
    local el
    el=sec:Dropdown({Title=T(title),Desc=T(desc or ""),Values=names,Value=current(),Multi=multi==true,Callback=function(v)
        if not guard() then return end
        if multi then local out={}; for _,n in ipairs(type(v)=="table" and v or {}) do out[#out+1]=toId[n] or n end; S[key]=out
        else if v~=nil then S[key]=toId[v]; if S[key]==nil then S[key]=v end end end
        save()
    end})
    if type(items)=="function" then
        R.Refreshers[#R.Refreshers+1]=function()
            local ok,list=pcall(items)
            if not ok or type(list)~="table" or #list==0 then return end
            setItems(list)
            local was=R.Hydrating; R.Hydrating=true
            pcall(function() el:Refresh(names); el:Select(current()) end)
            R.Hydrating=was
        end
    end
    return el
end

-- each tab is built on its own thread (v1.1.2): an error OR a step that never finishes shows in that tab,
-- with the step it was on, instead of stopping the whole window and the jobs
local BUILDS={}
local function buildCard(tab,name,fn)
    local b={name=name,tab=tab,done=false,err=nil,step=""}
    BUILDS[#BUILDS+1]=b
    task.spawn(function()
        CUR_BUILD=b
        local ok,e=pcall(fn)
        if CUR_BUILD==b then CUR_BUILD=nil end
        b.done=true
        if not ok then b.err=tostring(e) end
    end)
end
local function buildReport()
    local t0=clock()
    while clock()-t0<4 do
        local all=true
        for _,b in ipairs(BUILDS) do if not b.done then all=false end end
        if all then break end
        task.wait(.1)
    end
    local bad={}
    for _,b in ipairs(BUILDS) do
        local why=nil
        if not b.done then why=L("stuck at: ","ค้างที่: ")..b.step elseif b.err then why=b.err..L(" (at: "," (ตอน: ")..b.step..")" end
        if why then
            bad[#bad+1]=b.name..": "..why
            warn("[Tristan] building "..b.name.." failed: "..why)
            pcall(function()
                local sec=b.tab:Section({Title="Error: "..b.name,Side="Left",Opened=true})
                sec:Paragraph({Title=L("This card could not be built - send this text","สร้างการ์ดนี้ไม่ได้ ส่งข้อความนี้มา"),Desc=why})
            end)
        end
    end
    R.BuildReport=(#bad==0) and "" or table.concat(bad,"\n")
    if #bad>0 then R.LastError="window: "..bad[1] end
end
R.Hydrating=true
local cHome=Window:Category({Title="",Standalone=true})
local tHome=cHome:Tab({Title=T("Home"),Icon="draw:crown"})
local cFarm=Window:Category({Title=T("Farm")})
local tWB=cFarm:Tab({Title=T("World Boss"),Icon="draw:trophy"})
local tRush=cFarm:Tab({Title=T("Boss Rush"),Icon="draw:trophy"})
local tRaid=cFarm:Tab({Title=T("Raid"),Icon="draw:trophy"})
local tER=cFarm:Tab({Title=T("Element Rush"),Icon="draw:star"})
local tStory=cFarm:Tab({Title=T("Story"),Icon="draw:crown"})
local tGuild=cFarm:Tab({Title=T("Guild"),Icon="draw:crown"})
local tBattle=cFarm:Tab({Title=T("Battle"),Icon="draw:star"})
local cSum=Window:Category({Title=T("Summon")})
local tSum=cSum:Tab({Title=T("Fast summon"),Icon="draw:star"})
local tAuc=cSum:Tab({Title=T("Auction"),Icon="draw:trophy"})
local cSet=Window:Category({Title=T("Settings")})
local tSet=cSet:Tab({Title=T("System"),Icon="draw:crown"})
local tHook=cSet:Tab({Title=T("Webhook"),Icon="draw:star"})

buildCard(tHome,"Home",function()
    local s=section(tHome,"Status","Left")
    UI.Home=s:Paragraph({Title=T("Status"),Desc="…"})
    local s2=section(tHome,"Rewards","Right")
    tog(s2,"AutoClaim","Auto claim rewards","Claims the daily login reward, finished quests, the quest bonus and milestones when the game shows them ready.")
    UI.Claim=s2:Paragraph({Title=T("Status"),Desc="…"})
end)
buildCard(tRaid,"Raid",function()
    local s=section(tRaid,"Raid","Left")
    tog(s,"AutoRaid","Auto Raid","Makes a raid room by yourself and starts it from Infinite mode. The game's own auto raid then plays raid after raid.")
    pick(s,"RaidBoss","Raid boss","",function()
        local items={}
        if G.Raid then
            pcall(function() if type(G.Raid.Refresh)=="function" then G.Raid.Refresh() end end)
            for _,k in ipairs(G.Raid.List or {}) do local b=G.Raid.Bosses and G.Raid.Bosses[k]; items[#items+1]={k,tostring(type(b)=="table" and b.name or k)} end
        end
        return items
    end,false)
    pick(s,"RaidDiff","Difficulty","",function()
        local diffs={}
        for i,dd in ipairs((G.Raid and G.Raid.Diffs) or {}) do if type(dd)=="table" then diffs[#diffs+1]={i,tostring(dd.name or i)..(tonumber(dd.rec) and (" (rec "..F.fmt(dd.rec)..")") or "")} end end
        return diffs
    end,false)
    pick(s,"RaidStyle","Raid style","Solo = a room just for you. Host = make a party, wait for players, start. Join = join an open party in this server.",
        {{"Solo",T("Solo")},{"Host",T("Host a party")},{"Join",T("Join a party")}},false)
    slider(s,"PartyMin","Host: start when players reach","",2,4,1)
    slider(s,"PartyWait","Host: start anyway after (s)","",10,600,10)
    tog(s,"JoinBoss","Join: only parties of my raid boss","")
    slider(s,"JoinWait","Join: leave if the leader has not started after (s)","",20,600,10)
    pick(s,"JoinFallback","Join: when no party is open","",{{"Wait",T("Wait and look again")},{"Host",T("Host a party")},{"Solo",T("Solo")}},false)
    pick(s,"PartyVote","Pet vote","",{{"Mine",T("My pet")},{"Leader",T("The leader's pet")}},false)
    tog(s,"RaidRepeat","Repeat raids (game's auto raid)","On: the game starts the next raid by itself. Off: back to Infinite after each raid and the hub starts the next one.")
    slider(s,"RaidDelay","Seconds before pressing on the result","",0,15,1)
    UI.Raid=s:Paragraph({Title=T("Status"),Desc="…"})
end)
buildCard(tER,"Element Rush",function()
    local s=section(tER,"Element Rush","Left")
    tog(s,"AutoER","Auto Element Rush","Fights each element boss while it still has free wins today (3 per boss). Never uses an Elemental Key. Your team for that boss must already be of the right element.")
    pick(s,"ERBosses","Bosses (none = all)","",function()
        local items={}
        for _,k in ipairs((G.ER and G.ER.List) or {}) do items[#items+1]={k,F.erName(k)} end
        return items
    end,true)
    tog(s,"ERLeave","Leave Story / Raid for Element Rush","")
    slider(s,"ERDelay","Seconds before pressing on the result","",0,15,1)
    UI.ER=s:Paragraph({Title=T("Status"),Desc="…"})
end)
buildCard(tWB,"World Boss",function()
    local s=section(tWB,"World Boss","Left")
    tog(s,"AutoWB","Auto World Boss","Fight the World Boss whenever he is up and not beaten. Goes from Infinite mode by itself.")
    tog(s,"WBAgain","Fight again while he lives","After your team falls, press FIGHT AGAIN while the boss is still alive (the game lets you fight him as often as you like).")
    tog(s,"WBLeaveStory","Leave Story for the World Boss","When the boss comes while you are in a story stage: leave at the stage result (or after the wait below) and fight him.")
    tog(s,"WBBags","Open World Boss loot bags","Opens the loot bags the World Boss gave you, one at a time.")
    slider(s,"WBDelay","Seconds before pressing on the result","",0,15,1)
    UI.WB=s:Paragraph({Title=T("Status"),Desc="…"})
end)
buildCard(tRush,"Boss Rush",function()
    local s=section(tRush,"Boss Rush","Left")
    tog(s,"AutoRush","Auto Boss Rush","Starts the Boss Rush when the beasts are not resting. Goes from Infinite mode by itself.")
    pick(s,"RushId","Rush","",function()
        local items={}
        for _,r in ipairs((G.Rush and G.Rush.Rushes) or {}) do if type(r)=="table" and r.id then items[#items+1]={r.id,tostring(r.name or r.id)} end end
        return items
    end,false)
    slider(s,"RushBank","Bank after beast (0 = never)","Between beasts the hub presses CONTINUE. With a number, it presses QUIT & BANK once that many beasts are down.",0,10,1)
    tog(s,"RushLeaveStory","Leave Story for the Boss Rush","When the rush is ready while you are in a story stage: leave at the stage result (or after the wait) and start it.")
    slider(s,"RushDelay","Seconds before pressing on the result","",0,15,1)
    UI.Rush=s:Paragraph({Title=T("Status"),Desc="…"})
end)
buildCard(tStory,"Story",function()
    local s=section(tStory,"Story","Left")
    tog(s,"AutoStory","Auto Story","Starts a story stage from Infinite mode. The game's own story auto then goes on stage after stage.")
    pick(s,"StoryPick","Which stage","Continue = the game's next stage to clear. Pick = the stage code below.",{{"Continue",T("Continue")},{"Stage",T("Pick")}},false)
    s:Input({Title=T("Stage code (chapter-stage)"),Value=S.StoryStage,Placeholder=T("e.g. 3-5"),Callback=function(v)
        if not guard() then return end
        S.StoryStage=tostring(v or ""); save()
    end})
    pick(s,"StoryDiff","Difficulty","",function()
        local diffs={}
        for i,dd in ipairs((G.Story and G.Story.Diffs) or {}) do if type(dd)=="table" then diffs[#diffs+1]={i,tostring(dd.name or i)} end end
        return diffs
    end,false)
    pick(s,"StoryAfter","After a stage","Next = map after map until you lose. Repeat = the same stage again and again. Off = back to Infinite, the hub starts again.",
        {{"Next",T("Next")},{"Repeat",T("Repeat")},{"Off",T("Off")}},false)
    slider(s,"StoryLeaveWait","Max wait in a stage before leaving (s)","Only used when the World Boss / Boss Rush wants you and the stage result has not come yet.",20,600,10)
    UI.Story=s:Paragraph({Title=T("Status"),Desc="…"})
end)
buildCard(tGuild,"Guild",function()
    local s=section(tGuild,"Guild","Left")
    tog(s,"AutoGuild","Auto guild rewards","Daily check-in, the guild chest, finished guild quests and the guild boss reward, when the game shows them ready.")
    tog(s,"AutoGBoss","Auto guild boss","Fights the guild boss while you have attempts today (from Infinite). Presses TRY AGAIN while attempts are left.")
    tog(s,"GBLeave","Leave Story / Raid for the guild boss","")
    slider(s,"GBDelay","Seconds before pressing on the result","",0,15,1)
    UI.Guild=s:Paragraph({Title=T("Status"),Desc="…"})
end)
buildCard(tBattle,"Battle",function()
    local s=section(tBattle,"Battle","Left")
    tog(s,"FocusBoss","Focus the boss","Taps the boss of every wave for you, so the whole team hits it (an enemy with taunt still pulls them).")
    tog(s,"FocusElite","Focus elites too","When there is no boss in the wave, focus an elite enemy.")
    UI.Focus=s:Paragraph({Title=T("Status"),Desc="…"})
    local sr=section(tBattle,"Knocked out","Left")
    tog(sr,"AutoRetry","Try again when the team falls","Presses the game's TRY AGAIN (free restart) when your team is knocked out. Never uses a Revive Token or Robux. In a raid only the leader can restart.")
    slider(sr,"RetryDelay","Seconds before pressing","",0,10,1)
    UI.Retry=sr:Paragraph({Title=T("Status"),Desc="…"})
    local st=section(tBattle,"Team per mode","Right")
    st:Paragraph({Title="",Desc=T("Before the hub starts a mode it switches to this team slot (0 = leave the team as it is). Element Rush uses the game's own team per boss.")})
    local slots={{0,"0 ("..L("no change","ไม่เปลี่ยน")..")"},{1,"1"},{2,"2"},{3,"3"},{4,"4"},{5,"5"}}
    pick(st,"TeamWB","Team for World Boss","",slots,false)
    pick(st,"TeamRush","Team for Boss Rush","",slots,false)
    pick(st,"TeamRaid","Team for Raid","",slots,false)
    pick(st,"TeamStory","Team for Story","",slots,false)
    pick(st,"TeamGBoss","Team for Guild boss","",slots,false)
    pick(st,"TeamInf","Team for Infinite","",slots,false)
    UI.Team=st:Paragraph({Title=T("Status"),Desc="…"})
    local sb=section(tBattle,"Best team","Right")
    tog(sb,"AutoBest","Auto best team","Every minute, works out your strongest team with the game's own power number (team auras included) and puts it on while you are in Infinite mode. Changing the team restarts the wave. It changes the team slot in use.")
    slider(sb,"BestMargin","Swap only when stronger by (%)","",0,50,1)
    sb:Button({Title=T("Put the best team on now"),Callback=function()
        if not guard() then return end
        F.bestApply(true)
        HUB.notify(T("Best team"),R.Best.note)
    end})
    UI.Best=sb:Paragraph({Title=T("Status"),Desc="…"})
    local s2=section(tBattle,"Game settings","Right")
    s2:Button({Title=T("Battle speed: set to max"),Desc=T("Sends the game's speed setting with the highest speed your account has (2x free, 3x with the pass)."),Callback=function()
        if not guard() then return end
        local d=F.data(); local mx=2
        if d and G.Defs and type(G.Defs.MaxSpeed)=="function" then local ok,v=pcall(G.Defs.MaxSpeed,d); if ok and tonumber(v) then mx=tonumber(v) end end
        F.fire("Setting","speed",mx); HUB.notify(T("Battle"),"speed "..mx.."x")
    end})
    s2:Button({Title=T("Auto specials: on"),Desc=T("Turns the game's AUTO (specials) on."),Callback=function()
        if not guard() then return end
        local d=F.data()
        if d and d.auto==true then HUB.notify(T("Battle"),L("already on","เปิดอยู่แล้ว")); return end
        F.fire("Setting","auto",true); HUB.notify(T("Battle"),"AUTO ON")
    end})
end)
buildCard(tSum,"Summon",function()
    local s=section(tSum,"Fast summon","Left")
    UI.SumToggle=tog(s,"AutoSummon","Fast summon","Summons straight away with no reveal animation, as fast as the server takes it (x50 every 2 s). Never saved ON.",function(v)
        local M=R.Sum
        if v then M.n=0; M.tooFast=0; M.next=0; M.noDrop=0; M.checkGems=nil; M.note=L("starting","กำลังเริ่ม") else M.on=false; M.note=L("turned off by you","คุณปิดเอง") end
    end)
    local function bannerItems()
        local items={{"",T("(standard)")}}
        for _,b in ipairs(F.liveBanners()) do items[#items+1]={b.id,tostring(b.name or b.id)} end
        return items
    end
    UI.Banner=pick(s,"SumBanner","Banner","",bannerItems,false)
    pick(s,"SumCount","Pulls per request","",{{1,"x1"},{10,"x10"},{50,"x50"}},false)
    slider(s,"SumGap","Extra wait between summons (s)","The server takes one summon per 1 s (x50: 2 s). This adds time on top, so the game is not flooded with updates.",0,10,0.5)
    pick(s,"SumTier","Luck","",{{"normal",T("normal")},{"gold",T("gold")},{"diamond",T("diamond")}},false)
    s:Input({Title=T("Keep gems"),Desc=T("Stops before gems would go under this number."),Value=tostring(S.SumKeep),Placeholder="0",Callback=function(v)
        if not guard() then return end
        S.SumKeep=math.floor(clamp(tonumber(v) or 0,0,1e12)); save()
    end})
    pick(s,"SumStopAt","Stop at rarity","Stops when a champion of this rarity or higher comes.",{{"Off",T("Off")},{"Epic","Epic"},{"Legendary","Legendary"},{"Mythic","Mythic"},{"Secret","Secret"}},false)
    local function charItems()
        local list={}
        for k,c in pairs((G.Defs and G.Defs.Chars) or {}) do
            local rk=F.rank(k)
            if rk>=3 and type(c)=="table" then list[#list+1]={k,tostring(c.name or k).." ("..tostring(RANK_NAME[rk] or "?")..")",rk} end
        end
        table.sort(list,function(a,b) if a[3]~=b[3] then return a[3]>b[3] end; return a[2]<b[2] end)
        return list
    end
    UI.Chars=pick(s,"SumStopChars","Stop on these champions","",charItems,true)
    s:Input({Title=T("Max requests (0 = no limit)"),Value=tostring(S.SumMax),Placeholder="0",Callback=function(v)
        if not guard() then return end
        S.SumMax=math.floor(clamp(tonumber(v) or 0,0,100000)); save()
    end})
    s:Button({Title=T("Free summon (daily)"),Desc=T("Uses the free daily x10 when it is ready."),Callback=function()
        if not guard() then return end
        HUB.notify(T("Summon"),F.freeSummon())
    end})
    UI.Sum=s:Paragraph({Title=T("Status"),Desc="…"})
end)
buildCard(tAuc,"Auction",function()
    local s=section(tAuc,"Auction","Left")
    UI.AucToggle=tog(s,"AutoAuction","Auto auction","Looks for the items you typed and bids the smallest raise the game allows (start price, or +10%), never over your max. Spends gems; your gems are held while you are on top and come back if someone outbids you. Never saved ON.",function(v)
        if v then R.Auc.next=0; R.Auc.note=L("starting","กำลังเริ่ม") else R.Auc.note=L("turned off by you","คุณปิดเอง") end
    end)
    for i=1,3 do
        step("auction item "..i)
        s:Input({Title=T("Item")..i..T(": name contains"),Value=S.AucRules[i].q,Placeholder=T("e.g. dragon egg"),Callback=function(v)
            if not guard() then return end
            S.AucRules[i].q=string.sub(tostring(v or ""),1,40); save()
        end})
        s:Input({Title=T("Item")..i..T(": max gems"),Value=(S.AucRules[i].max>0 and tostring(S.AucRules[i].max) or ""),Placeholder="0",Callback=function(v)
            if not guard() then return end
            S.AucRules[i].max=math.floor(clamp(tonumber(v) or 0,0,1e12)); save()
        end})
    end
    tog(s,"AucBuyNow","Use BUY NOW when it is at or under my max","")
    tog(s,"AucMail","Claim auction mail","Presses the game's CLAIM ALL in the auction mail when something is waiting: items you won, bids returned, gems from sales, items that came back. Works with Auto auction off too. The mail holds 30; when it is full the game stops bids and sales.")
    s:Input({Title=T("Most gems held in bids at once (0 = no cap)"),Value=(S.AucBudget>0 and tostring(S.AucBudget) or ""),Placeholder="0",Callback=function(v)
        if not guard() then return end
        S.AucBudget=math.floor(clamp(tonumber(v) or 0,0,1e12)); save()
    end})
    slider(s,"AucEndMin","Only bid when it ends within (min, 0 = any time)","",0,240,5)
    slider(s,"AucEvery","Look again every (s)","",5,120,5)
    UI.Auc=s:Paragraph({Title=T("Status"),Desc="…"})
end)
buildCard(tSet,"Settings",function()
    local s=section(tSet,"System","Left")
    pick(s,"Lang","Language","Language changes after the hub is run again.",{{"TH","ไทย"},{"EN","English"}},false)
    pick(s,"UIStart","Window when the hub starts","",{{"Open",T("Open")},{"Hidden",T("Hidden")}},false)
    local keyEl=nil
    keyEl=s:Dropdown({Title=T("Open / close key"),Values={"RightControl","LeftControl","RightShift","LeftAlt","Insert","F1","K"},Value=S.MenuKey,Callback=function(v)
        if not guard() or type(v)~="string" then return end
        S.MenuKey=v; pcall(function() Window:SetToggleKey(Enum.KeyCode[v]) end); save()
    end})
    tog(s,"AntiAFK","Anti-AFK","Stops the game from kicking you for being idle while the hub plays on its own. Best left on.")
    tog(s,"Rerun","Re-run after teleport","Runs the hub again after the game rejoins you (AFK rejoin). Needs the script saved as the file named on the button below.")
    s:Paragraph({Title=SELF_FILE,Desc=L("Save the script under this name in your executor's workspace folder.","เซฟสคริปต์เป็นไฟล์ชื่อนี้ในโฟลเดอร์ workspace ของตัวรัน")})
    s:Button({Title=T("Save config now"),Callback=function() writeConfig(); HUB.notify("Tristan",L("saved","บันทึกแล้ว")) end})
    s:Button({Title=T("Stop all"),Callback=function()
        for _,k in ipairs({"AutoWB","AutoRush","AutoStory","AutoRaid","AutoER","AutoClaim","AutoGuild","AutoGBoss","AutoSummon","AutoAuction","FocusBoss","FocusElite","WBBags"}) do S[k]=false end
        R.Sum.on=false
        if HUB.UI.SumToggle then R.Hydrating=true; pcall(function() HUB.UI.SumToggle:Set(false) end); task.delay(.1,function() R.Hydrating=false end) end
        save(); HUB.notify("Tristan",L("everything is off (switches show it after a re-run)","ปิดทุกอย่างแล้ว (สวิตช์จะแสดงหลังรันใหม่)"))
    end})
    s:Button({Title=T("Stop All & Close"),Callback=function()
        for _,k in ipairs({"AutoWB","AutoRush","AutoStory","AutoRaid","AutoER","AutoClaim","AutoGuild","AutoGBoss","AutoSummon","AutoAuction","FocusBoss","FocusElite","WBBags"}) do S[k]=false end
        writeConfig(); HUB.Stop()
    end})
    local si=section(tSet,"Event inspector","Right")
    si:Paragraph({Title="",Desc=T("Records only the names of the game's battle events and their fields for 120 s (max 300) into a file. Sends nothing to the game. Use it while you play the mode named in the MD as unknown.")})
    si:Button({Title=T("Start recording (120 s)"),Callback=function()
        if not guard() then return end
        R.Insp.list={}; R.Insp.until_=clock()+120; R.Insp.on=true; R.Insp.note=L("recording…","กำลังบันทึก…")
    end})
    si:Button({Title=T("Stop and save"),Callback=function()
        if not guard() then return end
        R.Insp.on=false; F.inspSave()
    end})
    UI.Insp=si:Paragraph({Title=T("Status"),Desc="…"})
end)
buildCard(tHook,"Webhook",function()
    local s=section(tHook,"Webhook","Left")
    tog(s,"HookOn","Send to Discord","The link is kept only in your config file on this computer.")
    s:Input({Title=T("Discord webhook link"),Value=(S.Webhook~="" and "••••••" or ""),Placeholder="https://discord.com/api/webhooks/...",ClearOnFocus=true,Callback=function(v)
        if not guard() then return end
        v=tostring(v or "")
        if v=="••••••" then return end
        if v=="" or string.find(v,"^https://[%w%.]*discord%.com/api/webhooks/") or string.find(v,"^https://discordapp%.com/api/webhooks/") then
            S.Webhook=v; save(); HUB.notify("Webhook",v=="" and L("link cleared","ลบลิงก์แล้ว") or L("link saved","บันทึกลิงก์แล้ว"))
        else HUB.notify("Webhook",L("that is not a Discord webhook link","นี่ไม่ใช่ลิงก์ Discord webhook")) end
    end})
    s:Input({Title=T("Ping user ID"),Value=S.HookPing,Placeholder="123456789012345678",Callback=function(v)
        if not guard() then return end
        S.HookPing=string.match(tostring(v or ""),"^%d+$") or ""; save()
    end})
    pick(s,"HookSumAt","Summon at rarity","",{{"Off",T("Off")},{"Epic","Epic"},{"Legendary","Legendary"},{"Mythic","Mythic"},{"Secret","Secret"}},false)
    tog(s,"HookWB","World Boss result","")
    tog(s,"HookRush","Boss Rush result","")
    tog(s,"HookRaid","Raid result","")
    tog(s,"HookER","Element Rush result","")
    s:Button({Title=T("Send a test"),Callback=function()
        if not guard() then return end
        if S.Webhook=="" or not S.HookOn then HUB.notify("Webhook",L("turn it on and paste the link first","เปิดสวิตช์และใส่ลิงก์ก่อน")); return end
        F.hook("Tristan Hub",L("test message","ข้อความทดสอบ"),0x844EFF)
    end})
    UI.Hook=s:Paragraph({Title=T("Status"),Desc="…"})
end)

local lastDesc=setmetatable({},{__mode="k"})
local function safeDesc(el,txt)
    if not el or lastDesc[el]==txt then return end
    lastDesc[el]=txt
    pcall(function() el:SetDesc(txt) end)
end
function F.refreshUI()
    local now=F.now()
    safeDesc(UI.Home,F.homeText())
    safeDesc(UI.WB,F.wbText(now))
    safeDesc(UI.Rush,F.rushText(now))
    safeDesc(UI.Story,F.storyText())
    safeDesc(UI.Sum,F.sumText())
    safeDesc(UI.Raid,F.raidText())
    do
        local Au=R.Auc; local lines={}
        lines[1]=(S.AutoAuction and L("ON","เปิด") or L("Off","ปิด"))..L(" · bids "," · บิดไป ")..Au.bids..L(" · bought "," · ซื้อไป ")..Au.buys
        local d=F.data()
        if d then local total,_,n=F.aucHeld(d,nil); lines[#lines+1]=L("gems held in bids: ","เพชรที่ค้างในการบิด: ")..F.fmt(total).." ("..n..")" end
        for i=1,3 do local r=S.AucRules[i]; if r.q~="" then lines[#lines+1]=i..". "..r.q.." ≤ "..F.fmt(r.max)..": "..tostring(Au.seen[i] or "—") end end
        if d then lines[#lines+1]=L("mail waiting: ","เมลที่รอเคลม: ")..F.mailCount(d)..L(" · claimed "," · เคลมไป ")..Au.mailN..(Au.mailGems>0 and (" (+"..F.fmt(Au.mailGems)..")") or "")..(Au.mailNote~="" and (" · "..Au.mailNote) or "") end
        if Au.note~="" then lines[#lines+1]=Au.note end
        safeDesc(UI.Auc,table.concat(lines,"\n"))
    end
    safeDesc(UI.Best,(R.Best.preview~="" and (L("best: ","ทีมที่ดีที่สุด: ")..R.Best.preview) or L("best: not worked out yet","ทีมที่ดีที่สุด: ยังไม่ได้คำนวณ"))..(R.Best.note~="" and ("\n"..R.Best.note) or ""))
    safeDesc(UI.Retry,(S.AutoRetry and L("ON","เปิด") or L("Off","ปิด"))..L(" · restarts "," · เริ่มใหม่ไป ")..R.Retry.n..(R.Retry.note~="" and ("\n"..R.Retry.note) or "")..(R.Revive and L("\nthe game is offering a restart","\nเกมกำลังให้เริ่มใหม่") or ""))
    safeDesc(UI.ER,F.erText())
    safeDesc(UI.Team,(R.Team.note~="" and R.Team.note or "—")..L("\nteam slot now: ","\nช่องทีมตอนนี้: ")..tostring(F.teamSlot(F.data())))
    safeDesc(UI.Claim,(S.AutoClaim and L("ON","เปิด") or L("Off","ปิด"))..L(" · claimed "," · เคลมไป ")..R.Claim.n..(R.Claim.note~="" and ("\n"..R.Claim.note) or ""))
    safeDesc(UI.Hook,(S.Webhook~="" and L("link set","มีลิงก์แล้ว") or L("no link","ยังไม่มีลิงก์"))..(R.Hook.note~="" and (" · "..R.Hook.note) or ""))
    local Gd=R.Guild
    safeDesc(UI.Guild,L("boss attempts left: ","สิทธิ์บอสกิลด์ที่เหลือ: ")..F.gbTries()..L(" · fights "," · ตีไป ")..Gd.fights..L(" · claimed "," · เคลมไป ")..Gd.n..(Gd.note~="" and ("\n"..Gd.note) or ""))
    safeDesc(UI.Insp,(R.Insp.on and (L("recording: ","กำลังบันทึก: ")..#R.Insp.list) or L("off","ปิด"))..(R.Insp.note~="" and ("\n"..R.Insp.note) or ""))
    local Fo=R.Focus
    safeDesc(UI.Focus,(Fo.note~="" and Fo.note or "—")..L("\ntaps sent: ","\nแตะไปแล้ว: ")..Fo.sent)
    pcall(function() Window:SetSummary(F.modeText()) end)
end

-- ===================== start =====================
function HUB.Stop()
    if not R.Run then return end
    R.Run=false
    for _,c in ipairs(R.Conns) do pcall(function() c:Disconnect() end) end
    R.Conns={}
    pcall(function() Window:Destroy() end)
    if ENV.TristanRB==HUB then ENV.TristanRB=nil end
end

do
    local function listen(name,fn)
        local r=F.remote(name)
        if r and r.OnClientEvent then local c=r.OnClientEvent:Connect(fn); R.Conns[#R.Conns+1]=c end
    end
    listen("Battle",function(kind,p) local ok,e=pcall(F.onBattle,kind,p); if not ok then R.LastError="event "..tostring(kind)..": "..tostring(e) end end)
    listen("Data",function(p) if type(p)=="table" then R.Data=p; R.Team.kept=nil end end)
    listen("TeamSlot",function(p) if type(p)=="number" then R.Team.kept=p end end)
    listen("Party",function(kind,p)
        if kind=="closed" then R.Party=nil; R.Raid.hostAt=nil; R.Raid.joinedAt=nil
        elseif type(p)=="table" then
            R.Party=p
            if p.state~="lobby" then R.Raid.hostAt=nil; R.Raid.joinedAt=nil end
        end
    end)
end

-- anti-AFK: Roblox disconnects a player who gives no input for ~20 min, so after ~15-20 min the session dropped and the
-- script with it ("ประมาณ 15-20 นาทีมันจะดับ; ถ้ายังกดที่เกมอยู่ไม่ดับ"). The hub plays on its own with no real input.
-- Two layers: reset the timer the instant Roblox warns (LP.Idled), AND nudge every 60 s so the timer never reaches it
-- (the proactive loop works even if the Idled event never arrives, which is why the old Idled-only version failed).
do
    local okVU,VU=pcall(function() return game:GetService("VirtualUser") end)
    if okVU and VU then
        local VIM=nil; pcall(function() VIM=game:GetService("VirtualInputManager") end)
        local function nudge()
            -- click-based anti-AFK. VirtualUser's CaptureController detaches from the game first, so these left/right
            -- clicks register as input but never press a game button.
            pcall(function() VU:CaptureController(); VU:ClickButton1(Vector2.new()); VU:ClickButton2(Vector2.new()) end)
            -- VirtualInputManager is a lower-level input path that resets AFK on games that ignore VirtualUser. Use a
            -- mouse-move (not a button) so it can never hit a game button by accident.
            if VIM then pcall(function() VIM:SendMouseMoveEvent(10,10,game) end) end
        end
        local ok,c=pcall(function()
            return LP.Idled:Connect(function()
                if not R.Run or not S.AntiAFK then return end -- the switch in Settings > System turns this on/off live
                nudge()
            end)
        end)
        if ok and c then R.Conns[#R.Conns+1]=c end
        task.spawn(function()
            while R.Run do
                task.wait(60)
                if R.Run and S.AntiAFK then nudge() end
            end
        end)
    end
end
if S.UIStart=="Hidden" then pcall(function() Window:SetVisible(false) end) end
if S.Rerun then
    pcall(function()
        local q=(type(syn)=="table" and syn.queue_on_teleport) or queue_on_teleport
        if type(q)=="function" and fileExists(SELF_FILE) then q('loadstring(readfile("'..SELF_FILE..'"))()') end
    end)
end
task.spawn(function()
    local ok,info=pcall(function() return game:GetService("MarketplaceService"):GetProductInfo(PLACE_ID) end)
    if ok and type(info)=="table" and type(info.Name)=="string" then GAME_NAME=info.Name end
end)
-- startup (v1.2.0): the window is up now; the backend loads in stages with time limits, then the lists are filled and
-- the saved values put back, then Ready. Jobs and every control callback wait for Ready.
R.Hydrating=false
R.UIBuilt=true
task.spawn(function()
    R.Stage=L("waiting for the game to load","รอเกมโหลด")
    local t0=clock()
    while R.Run and clock()-t0<30 do
        local ok,loaded=pcall(function() return game:IsLoaded() end)
        if not ok or loaded then break end
        task.wait(.2)
    end
    HUB.loadModules(8)
    R.Stage=L("waiting for your player data","รอข้อมูลผู้เล่น")
    t0=clock()
    while R.Run and not F.data() and clock()-t0<15 do task.wait(.2) end
    if R.Mode=="unknown" then R.Mode=F.guessMode() or "unknown" end
    R.Stage=L("filling the lists","กำลังเติมรายการ")
    for i,fn in ipairs(R.Refreshers) do
        local done=false
        task.spawn(function() pcall(fn); done=true end)
        local t1=clock()
        while not done and clock()-t1<2 do task.wait(.05) end
        if not done then R.ModFail[#R.ModFail+1]=L("list ","รายการ ")..i..L(" did not fill (no answer)"," เติมไม่ได้ (ไม่ตอบ)"); R.Hydrating=false end
    end
    buildReport()
    R.Stage=""
    R.Ready=true
    print("[Tristan] RollBrawl hub v"..VERSION.." ready"..(#R.ModFail>0 and (" (modules missing: "..table.concat(R.ModFail,", ")..")") or ""))
end)

-- worker: 4 jobs per second; the window text twice a second.
-- v1.4.4: the whole tick is wrapped in pcall so one bad tick can never kill the loop, it writes a heartbeat (R.Beat)
-- that the supervisor below watches, and a generation token (R.WorkerGen) makes sure only the newest loop runs.
local workerTick=0
R.WorkerGen=0
local function workerLoop()
    R.WorkerGen=R.WorkerGen+1
    local myGen=R.WorkerGen
    local last=clock()
    while R.Run and myGen==R.WorkerGen do
        R.Beat=clock()
        local ok,err=pcall(function()
            local now_c=clock()
            if now_c-last>1.25 then R.LagUntil=now_c+10; R.LagGap=now_c-last end -- the worker should come back every 0.25 s
            last=now_c
            job("Mode",F.modeTick)
            job("WB view",F.wbViewTick)
            job("Bags",F.bagTick)
            job("Focus",F.focusTick)
            job("Summon",F.sumTick)
            job("Claim",F.claimTick)
            job("Guild",F.guildTick)
            job("Retry",F.retryTick)
            job("Best team",F.bestTick)
            job("Hook",F.hookTick)
            job("Auction",F.aucTick)
            workerTick=workerTick+1
            if workerTick%4==0 then pcall(F.refreshUI) end
            if workerTick%240==0 then pcall(F.prune) end
        end)
        if not ok then R.LastError="worker: "..tostring(err) end
        task.wait(.25)
    end
end
task.spawn(workerLoop)

-- supervisor: if the worker stops writing its heartbeat (an error killed the thread, or the executor paused it) while
-- the hub is still alive, start it again. This recovers the "only our script stopped, the game is still fine" case.
-- NOTE: if the executor unloads the whole script, this thread dies too and cannot help - use the executor's Auto-Execute.
task.spawn(function()
    while R.Run do
        task.wait(3)
        if R.Run and R.Ready and R.Beat and (clock()-R.Beat)>5 then
            R.LastError=L("the worker had stopped; restarted it","worker หยุดไป เริ่มใหม่ให้แล้ว")
            task.spawn(workerLoop)
        end
    end
end)
end)()
