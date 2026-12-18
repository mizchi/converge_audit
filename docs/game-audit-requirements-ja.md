# 検証可能リアルタイムゲーム監査 要求仕様

更新日: 2026-08-12

## 1. 目的と適用範囲

本仕様は、次の三者を接続するゲーム監査実装が満たすべき要求を定める。

1. プレイヤーごとのlocal-first DB
2. 同じparty、match、zone、encounterに属するpeer
3. 低頻度でcheckpointまたは完全replayを処理する権威サーバー

対象は1:N協力PvE、N:N敵対PvP、不規則なopen-world encounterである。リアルタイム表示を
中央承認待ちにせず、あとから操作列、状態遷移、item生成・所有権を検証できなければならない。

この文書では次の語を規範的に使う。

- **MUST**: 安全性または相互運用性に必要。満たさなければ受理してはならない。
- **SHOULD**: gameplay、費用、可用性のため原則必要。外す場合は理由と代替策を記録する。
- **MAY**: game固有の選択。

実装状況は `Proven`、`Tested`、`Implemented`、`Partial`、`Pending` で表す。`Proven`は
MoonBit/Why3のモデル内だけを意味し、暗号強度や分散livenessまで含まない。

## 2. 信頼モデル

### AUD-TRUST-001: 入力は原則として敵対的に扱う（MUST）

client、peer、Queue payload、保存済みbundleの内容を単独では信用してはならない。署名、session、
manifest、epoch、parent、root、roster、authority identityを信頼境界の外側から固定した期待値と
照合する。bundle自身がauthority keyやtrusted checkpointを選べてはならない。

状態: `Tested`。三modeのcentral replayとwire tamper testがある。

### AUD-TRUST-002: Byzantine保証はfault boundを明示する（MUST）

witness/observer方式はroster sizeを`n`、最大fault数を`f`として`n > 3f`を要求し、certificateは
異なるroster memberから`n-f`承認を要求する。`f`を超える結託時の正当性は保証してはならない。

状態: `Proven + Tested`。

### AUD-TRUST-003: 証拠不足と不正確定を区別する（MUST）

timeout、packet loss、partition、under-quorum、証拠期限切れはcheat確定ではない。結果を
`provisional`、`pending`、`central replayへ昇格`のいずれかにし、不可逆な経済状態へ入れない。

状態: 判定contractは`Proven + Tested`、production appeal運用は`Pending`。

## 3. 汎用converge監査contract

### AUD-CORE-001: game固有規則を汎用層へ入れない（MUST）

`src/audit/`はcadence/retention、commitment射影、head分類、Merkle/authenticated-map、
application非依存の署名quorum・checkpoint配送・永続runtime契約だけを扱う。
cooldown、hit、visibility、score、loot、sampling rate等はgame packageが定義する。

状態: `Implemented`。

### AUD-CORE-002: checkpoint policyはfail-closedに開く（MUST）

有効なpolicyは次の包含関係を満たさなければならない。

```text
0 < event interval <= micro interval <= macro interval
macro interval <= event retention <= micro retention <= macro retention
```

不正なpolicyから`VerifiedCheckpointPolicy`を構築できてはならない。

状態: `Proven + Tested`。

### AUD-CORE-003: 共通checkpoint commitmentを固定する（MUST）

game固有checkpointは少なくとも次を共通contractへ射影する。

- scope/session ID
- epoch
- previous checkpoint digest
- game/rule manifest digest
- event root
- public state root
- effect/item-delta root
- hidden/sealed state commitment（必要な場合）

異なるsession、manifest、epoch、parentのrootを流用できてはならない。

状態: adapter contractは`Implemented + Tested`。各gameの意味的一致はgame testの責務。

### AUD-CORE-004: headはexact next parentだけ進める（MUST）

head更新は境界一致、未知の次epoch、`incoming_epoch = current_epoch + 1`、parent一致をすべて
満たす場合だけ`Advance`にする。同一digestの再送は`Duplicate`、同一epochの異digestは
`SameEpochFork`、次epochのwrong parentは`ParentFork`、飛び越しは`Gap`、過去は`Stale`とする。
境界不一致だけで相手をforkと告発してはならない。

状態: `Proven + Tested`。旧game classifierとの400組合せ互換testあり。

### AUD-CORE-005: 証拠精度を保持階層から計算する（MUST）

event、micro root、macro rootの順に証拠をpruneしてよいが、返せる局所化精度を過大表示しては
ならない。ageを`a`、intervalを`δ, μ, T`とすると精度は次のとおりとする。

```text
a <= event retention : δ
a <= micro retention : μ
a <= macro retention : T
otherwise             : evidence unavailable
```

負のage、期限切れ、矛盾したlatency入力はfail-closedにする。

状態: `Proven + Tested`。player-local Node SQLite/IndexedDBでは、appeal floorより古いACK済み連続prefixを
durable anchorへ畳み込むpruningを`Implemented + Tested`。認証済みfork/challenge/appeal参照を
active/resolvedのdurable holdとして保存し、active holdをprune対象から自動除外する経路も
`Proven + Tested`。署名済みhash-chain envelopeの取り込み、差し替え可能なauthenticator、source別durable
cursorとhold/cursorのatomic applyも`Proven + Tested`。
外部裁定システムのsingle-page pollingは件数/byte/timeout/受信deadlineを含め`Proven + Tested`。
poll jobのdurable schedule、期限付きlease、attempt fencing、指数backoff、restart回復、
operationalな`expired`/`escalated`停止も`Proven predicate + Tested refinement`。これらの終端状態は
active holdをdismissしない。階層event/micro/macroの自動worker、ゲーム固有のappeal/case裁定、
authority側history pruningは`Pending`。

### AUD-CORE-006: compact proofの計算量を境界化する（SHOULD）

macro内event leaf数は`ceil(T/δ)`、一leafへのMerkle descentは
`ceil(log2(ceil(T/δ)))` round以下とする。proof検証はtree全体の再送を要求してはならない。

状態: 算術API、Merkle/AuthMap、watermark駆動の階層builder、game checkpointへのroot adapterは
`Implemented + Tested`。player-local論理DBとNode SQLite relation/restartは追加済みだが、
物理DBからwatermark/proof nodeを供給する実運用接続は`Pending`。

## 4. eventとreplay

### AUD-EVENT-001: eventをsessionとauthorへ拘束する（MUST）

eventはcanonical payload、session、author key、counter、causal dependency、digest、signatureを
検証してから認証済み型へ昇格する。未登録key、hash不一致、署名不一致、foreign sessionは拒否する。

状態: `Implemented + Tested`。

### AUD-EVENT-002: equivocationを吸収的に扱う（MUST）

同じauthor/counterまたは同じ署名slotへ異なるdigestが現れた場合、equivocation evidenceを生成し、
どちらか一方を到着順で正当化してはならない。duplicateはidempotentでなければならない。

状態: merge predicateは`Proven + Tested`。`PlayerLocalAuditStore`も同一author/counterの
既存eventを上書きせず、equivocation evidenceをrestart可能なimageへ保持する。

### AUD-EVENT-003: causal dependency不足を正当なeventとして適用しない（MUST）

依存eventが未着ならbufferまたはgap recoveryへ送り、依存関係が満たされるまでgame stateへ適用しない。

状態: in-memory audit adapterは`Tested`。bounded fanout、指数retry、backpressure、
認証済みresponse/fork選択はpure runtime contractとして`Tested`。production socket transportは`Pending`。

### AUD-REPLAY-001: 正当性はdeterministic kernelで決める（MUST）

CRDT convergenceや署名の正しさだけでgame操作を合法としてはならない。game manifestに固定した
deterministic kernelが全入力を再生し、event/state/effect rootがcheckpointと一致した場合だけ
replay capabilityを生成する。

状態: prototype kernelは`Tested`。実ゲーム全規則への拡張は`Pending`。

### AUD-REPLAY-002: 許される並び替えを明示する（MUST）

独立操作、set/merge、同一epochの同時commandなど、可換性を定義した操作だけをcanonical orderへ
並び替えてよい。因果依存、cooldown消費、乱数seed、ownership transferを任意順に並び替えてはならない。

状態: PvP epochとattestation mergeは`Proven/Tested`。一般的なgame action algebraはgame側の責務。

### AUD-REPLAY-003: canonical wireを有界にdecodeする（MUST）

version、byte数、text長、item数、proof depth、page count、宣言長をallocation前に検査し、
非canonical encoding、truncation、未知version、予算超過を拒否する。

状態: `Proven + Tested`。

## 5. game mode別要求

### 5.1 1:N cooperative PvE

- `AUD-PVE-001`（MUST）: attackは事前にtelegraphされ、attack ID、発生tick、範囲、判定窓をmanifestへ固定する。
- `AUD-PVE-002`（MUST）: dodge/inputは署名intentとreceiptを持ち、client timeだけで成功判定しない。
- `AUD-PVE-003`（MUST）: HP、生死、clear、survivor、lootを同じdeterministic replayから導出する。
- `AUD-PVE-004`（MUST）: lootはclear、living recipient、checkpoint-bound effectの全条件なしに生成しない。
- `AUD-PVE-005`（MUST）: party全員が結託できる場合、peer署名だけで取引可能itemを確定しない。中央sample、独立witness、またはauthority receiptを要求する。

状態: prototype encounter/lootと、defense/damage phaseを分けたboss HP・署名済みplayer attack・
cooldown・boss clear reference kernel、確定済みraidからだけ作るcheckpoint-bound loot kernelは
`Proven + Tested`。raid lootはclear、生存、cooldown違反なし、equivocationなしの全条件を満たす
playerへ1個ずつ配り、encounter lootと同じasset idを使う。raid bundle（defense phaseのPvE bundle、
raid規則、署名済みplayer attack）のwire、raid kernelでlootを検査する中央再生、worker Queue経路は
`Tested locally`。overlap mechanicは`Pending`。

### 5.2 N:N adversarial PvP

- `AUD-PVP-001`（MUST）: player/team/referee/witness roster、rule manifest、fault boundをmatch開始前に固定する。
- `AUD-PVP-002`（MUST）: 同一epochのmove/attackは配送順ではなく公開された同時解決規則で処理する。
- `AUD-PVP-003`（MUST）: scoreは敵対原因によるalive-to-defeated遷移からのみ増加する。
- `AUD-PVP-004`（MUST）: equivocationしたplayer/witnessを有効command/approvalへ数えない。
- `AUD-PVP-005`（MUST）: peer finalityはcheckpoint、referee、manifestへ拘束された`n-f` witness certificateを要求する。
- `AUD-PVP-006`（MUST）: challenge、fork、under-quorum、高価値rank結果は中央replayへ昇格する。

状態: 公開状態epoch kernel、cooldown、単独capture objective、fixed-step projectile、team vision gate、
sealed stateの遅延reveal時期、witness gateは`Proven + Tested`。epoch間のprojectile持ち越しとsealed stateの
commitment照合は`Tested`。reveal時期前のwitness拒否と公開用release型は`Tested`。sealed epochを運ぶPvP wire v2と中央再生は`Tested`。worker DOのhead epochによるreveal判定は`Tested locally`。reveal後のbundleをDOから全peerへ配る経路は`Tested locally`。peer同士の直接中継は`Pending`。

### 5.3 irregular open world

- `AUD-OW-001`（MUST）: encounter結果を知る前にregistration slotとencounter digestを予約する。
- `AUD-OW-002`（MUST）: sampling seedはeligible setをsealした後に公開するcommit-revealとする。
- `AUD-OW-003`（MUST）: observer certificateは登録を証明するだけで、gameplay正当性を証明したと扱わない。
- `AUD-OW-004`（MUST）: plan、seal、registered count、Merkle root、AuthMap rootを同じepochへ拘束する。
- `AUD-OW-005`（MUST）: authority単独の履歴差替えを抑えるため、独立transparency publisherによるplan/seal publication proofを要求する。
- `AUD-OW-006`（MUST）: sample、challenge、equivocation、高価値、sparse economic outcomeは完全中央replayへ送る。
- `AUD-OW-007`（SHOULD）: 通常のunsampled outcomeはmanifest-bound witness certificateでprovisional finalityを得てよい。
- `AUD-OW-008`（MUST）: signing observerは署名を返す前にslot予約をatomicかつdurableにcommitする。

状態: selection/conflict/publication/central replay contractは`Proven + Tested`。公開pull、端末ローカル署名、
submit、durable quorum、sealまでのreference fanoutは`全mode Tested locally + remote E2E`。加えて
player-local SQLite leaseからMoonBit policyを経由するbounded HTTP pushをloopbackで検査した。
Cloudflare Durable Object SQLiteのobserver signing storeは予約先行、eviction復元、署名器失敗、
同時競合、schema/行破損fail-closedを`Tested locally`、2 slot/2 digestのcrash safetyをQuint/TLCで
`Model checked`。production端末/mobile DB、実credential付きpersistent socket、異なる実source間の
global fairnessは`Pending`。

## 6. item、inventory、marketplace

### AUD-ASSET-001: item生成をreplayへ拘束する（MUST）

item ID、recipient、kind、quantity、origin checkpoint、effect digestをcanonical effectとして生成し、
検証済みclear/reward ruleとeffect rootへ一致した場合だけcreation receiptを発行する。

状態: `Proven + Tested`。

### AUD-ASSET-002: listing時にoriginとcurrent ownerを検証する（MUST）

marketplace listingはauthority checkpoint、game manifest、witness certificate、origin receipt、
current owner/version、inventory root membershipを照合する。proof省略時も保存済みcurrent owner以外を
許可してはならない。

状態: `Tested locally + remote benchmark`。

### AUD-ASSET-003: inventory headをrollbackさせない（MUST）

assetごとのheadはeligible creation、proof成功、manifest一致、exact parent、epoch前進、
owner/version整合をすべて満たす場合だけtransactionで更新する。再送はidempotentにする。

状態: predicateは`Proven`、Durable Object integrationは`Tested locally`。

### AUD-ASSET-004: 後発rejectionを子孫へ伝播する（MUST for production）

originまたはtransferが後からreject/revokeされた場合、descendant ownershipとlisting eligibilityを
無効化し、appeal結果に応じて再計算する。

状態: clean lineage predicateは`Proven`、revoke/appeal/listing quarantineの有限状態機械は
`Model checked`。reference PvE Workerはorigin/transfer単位のrevision付きdecisionを履歴へ残し、
未解決revocationを索引付きで判定してactive listingを同じtransactionでquarantineする。
appeal後も旧nonceを自動復活させずfresh nonceを要求する経路まで`Tested locally`。
汎用open-world inventoryもverified origin/current headに加え、bounded authenticated sliceで登録した
中間transferを同じrevision付きdecision APIへ接続し、
複数の未解決revokeがすべてappealされるまでlisting/head更新を拒否する経路が`Tested locally`。
lineage admission predicateに加えて外部certificate admission predicateは`Proven`、retention
anchor/未証明transfer revoke拒否と、`appeal_open -> finalized | expired`、exact appeal target、
独立revocation、decision revisionは`Model checked`。reference PvEと汎用open-world endpointは
scheme別verifier registry、環境provisionしたarbiter roster、domain-separated statement、
issued/expires/clock-skew、appeal deadline、decision history/finalityのSQLite永続化へ接続し、
無署名、unknown arbiter、不正署名、期限切れ、wrong lineage binding、stale revision、期限外appealを
fail-closedにする。reference PvE originは別rosterのsourceが署名したactive holdを、asset/ancestor/
checkpointへexact bindしたcaseとして永続化し、case作成ではassetを変更せず、v2 arbiter certificateで
caseとlineageを同時にupholdする経路と、署名付きdismissalでcaseだけを閉じる経路まで
`Proven / Model checked / Tested locally`。dismissalが返すhold resolutionはsource再署名前のdraftであり、
source別durable notice、arbiter certificate再検証、source署名、next-cursor CAS、既存player-local inbox適用まで
接続済みである。さらにsource署名でaudience/unit/cursorを拘束するpoll credential、独立Cloudflare Workerの
SQLite lease/attempt fencing/指数backoff/alarm、publish前のexact envelope永続化とcrash後同一再送まで
`Model checked / Tested locally`。production rosterのrotation/revocation、case自動提出、外部signer serviceの
実deployment、transfer caseは`Pending`。

### AUD-ASSET-005: multi-asset checkpointを一括受理する（MUST）

同じinventory session、parent checkpoint、旧epochに属する1〜64 assetを、1つの署名済みcheckpointと
replay-witness certificateで認証する。asset ID順のcanonical write-setは各assetの旧head/versionと
次recordを拘束し、全origin、Merkle membership、owner/version、lineage eligibilityが成立した場合だけ
受理する。storage adapterは暗号検証後にtransaction内で全CAS前提とrevocationを再確認し、head、history、
idempotency recordを一括commitする。一要素のstale/revoke、途中crash、同一keyで異なるpayloadでは
一件も更新してはならず、同一key・同一payloadのretryはduplicate successにする。

状態: 10条件admission predicateは`Proven`、MoonBit wire/central verifierとCloudflare SQLite Durable
Objectのstale/revoke/fault rollback/idempotency integrationは`Tested locally`。player-local checkpoint
storeはIndexedDBへ接続済みだが、multi-asset inventory record自体のlocal write-set拡張は`Pending`。

## 7. 永続化、配送、障害時動作

この節の具体的な型、DB relation、transaction境界、ACK/retry状態遷移は
[persistence / transport実装契約](./game-audit-implementation-contract-ja.md)を規範とする。

- `AUD-OPS-001`（MUST）: signing reservation、head更新、inventory更新はcompare-and-setまたはDB transactionでatomicにする。
- `AUD-OPS-002`（MUST）: gap batchの一要素でも不正なら、正しかったprefixを含め一切commitしない。
- `AUD-OPS-003`（MUST）: Queue/outboxはat-least-once配送を前提にidempotency keyを持つ。
- `AUD-OPS-004`（MUST）: crash/restart後にtrusted anchor、head、outbox、replay result、inventory headを復元できる。
- `AUD-OPS-005`（MUST）: pruningはappeal windowと最悪replay時間を超えるまで必要証拠を消さない。
- `AUD-OPS-006`（SHOULD）: partition解消後、正直なreplicaは同じ認証済みheadへ収束する。

状態: SQLite Durable Object、中央replay Queue/idempotent outbox、checkpoint sealとatomicなoutbox、
direct authority RPC、lease/alarm retry/ACK、restart testは`Tested locally + remote E2E`。
2 peer・2 epochのQuint/TLC有限モデルではcrash/drop/partitionとbounded outbox下の安全性、network安定後の
authority finalityを`Model checked`。player-local論理DB、Node SQLite、browser IndexedDB参照adapterの
atomic seal/restart/ACK/破損検知は`Tested`。inventoryは署名済みcheckpoint、承認、recordを保存形式
`InventoryStoreImage`に持ち、再起動時にtrusted設定でcheckpointを確定し直して、recordから再計算した
rootが署名済みpublic state rootと一致したときだけ復元する（`Tested`）。この形式を端末DBへ書く接続は未実装。observer DBはCloudflare SQLite referenceまで`Tested`、
mobile SQLiteへのproduction接続、
witness quorum収集は公開pull/署名submit型referenceと有限Quint/TLCモデルまで`Tested locally / Model checked`。
端末側のローカル署名clientとhashed sourceごとのfixed-window隔離は`Tested locally + 全mode remote E2E`。
observer anchor headはNode replicaがSQLiteにhead・署名済み履歴・fork証拠を保存し、設定したpeerからHTTPでpullする。
envelopeの認証とheadの分類はMoonBitで行い、1ページを1 transactionで取り込む。partitionで分かれたreplicaが
中継peer経由で同じheadへ収束すること、authorityが2つの分岐に署名した場合に分岐が出会った時点でfork証拠が
残ることは`Tested locally`（`AUD-OPS-006`）。witnessを兼ねるreplicaは自分のchainがそのepochに持つdigestにだけcosignし、clientは`n > 3f`のrosterから
`n - f`のcosignを得たheadだけを証明書として保存する。authorityの二重署名でwitnessが分かれた場合と、
faultyなwitnessが両方に署名した場合でも、同じepochの2つのheadが両方証明されないことを`Tested locally`。
この保証は、clientが同じlogに対して同じrosterと`f`を使う場合に限る。witness鍵は1本の永続chainとだけ使い、
別のstoreや巻き戻したDBで再利用しない（再利用したwitnessはfaultyとして`f`に数える）。
replicaは設定したbootstrap peerに加え、到達できたpeerが配るpeer一覧からpull元を学ぶ。表の大きさは上限付きで、
選択とbackoffはMoonBitのpeer policyで行い、失敗が続いた発見peerは削除し、bootstrapは消さない（`Tested locally`）。
学んだpeerはpull元にだけ使い、witnessのrosterには入れない。名前解決後のprivate address検査と、
監査済みのwitness署名credentialは未実装。
東京clientから全modeの`apac-ne`、PvPの`wnam`/`weur` hintを各20 run測り、単一egressのrate-limit
回復後に並列3/4 quorumとsealが100/100成立した。
bounded HTTP outbound referenceは実装済みだが、persistent socket、NAT/botnetを含むglobalな
公平queueingのproduction分散livenessは`Pending`。

注意: Cloudflareの`replay_outbox`は中央replay job用、`checkpoint_outbox`はplayer checkpointを
sealと同じtransactionで保存するserver-side referenceである。端末側にはNode SQLiteとbrowser IndexedDBの
参照adapterを追加した。
checkpoint経路には実暗号producer/witness検証と
公開pull/ローカル署名/submit収集とNode SQLite端末DB参照adapterも接続済みだが、
production端末runtime・実credentialへの統合とpersistent socket fanoutは未実装である。

## 8. realtime性とゲーム表現

- `AUD-UX-001`（MUST）: movement、VFX、hit marker、回避feedbackをmacro checkpoint待ちで停止しない。
- `AUD-UX-002`（MUST）: display state、provisional result、economic finalityを別stateとして表現する。

  状態: reference browserはitemを`provisional | finalized | quarantined | expired`として表示し、
  後二者ではmarketplace操作を状態再確認へ置き換える。常時pollingせず、出品拒否応答と明示的な
  単一asset readだけを使う経路まで`Tested locally`。
- `AUD-UX-003`（SHOULD）: telegraph、projectile travel、charge/release、parry window、capture/hold、seed固定waveのように、検証可能な時間窓を面白さとして見せる。
- `AUD-UX-004`（SHOULD）: rollbackは見た目の位置補正より、rank、報酬、取引可能化、appeal状態へ主に適用する。
- `AUD-UX-005`（MUST）: clientだけが知るhidden stateや1-frame判定から、第三者検証なしに不可逆assetを生成しない。
- `AUD-UX-006`（MUST）: quorumに必要なpeer approvalは並列収集し、収集待ちをrender/input pathへ置かない。

event intervalはrendering frameやserver packet frequencyではない。現presetは次のとおりだが、
game実測により変更してよい。

| mode | event | micro | macro | event/micro/macro retention |
| --- | ---: | ---: | ---: | --- |
| N:N PvP | 16 ms | 250 ms | 2 s | 60 s / 5 min / 1 day |
| 1:N PvE | 33 ms | 1 s | 15 s | 2 min / 10 min / 1 day |
| open world | 50 ms | 2 s | 30 s | 5 min / 1 h / 7 days |

一様到着を仮定するengineering estimateは、平均finalityが
`macro/2 + mean validation latency`、保守上限が
`macro + p99 validation latency`である。これはSLAではなく、実測latencyを代入する式である。

`validation latency`には、敵対burstを除く`collection start + parallel quorum + seal`のrun単位合計を
使う。東京→`apac-ne` hintの各mode 20 runから得た値を代入すると次になる。sampleが少ないため
p99ではなくp95を使った保守的engineering budgetでありSLAではない。

| mode | macro | clean seal mean / p95 | 平均event→seal | 保守値（macro + measured p95） |
| --- | ---: | ---: | ---: | ---: |
| N:N PvP | 2 s | 0.744 / 1.238 s | 1.744 s | 3.238 s |
| 1:N PvE | 15 s | 0.865 / 1.268 s | 8.365 s | 16.268 s |
| open world | 30 s | 0.756 / 1.348 s | 15.756 s | 31.348 s |

macro間隔よりquorumが遅くても、collectionをpipelineできればcheckpoint頻度を落とす必要はない。
ただし未確定epoch数、保持量、rank/報酬settlement期限はこのtailを吸収できなければならない。

## 9. securityとproduction gate

- `AUD-SEC-001`（MUST）: collision-resistant hashと監査済みsignature実装を使用する。
- `AUD-SEC-002`（MUST）: message種別、session、world、epoch、purposeをdomain separationへ含める。
- `AUD-SEC-003`（MUST）: private keyをclient bundleやsource treeへ置かず、custody、委任、rotation、失効を定義する。
- `AUD-SEC-004`（MUST）: replay、cross-session、cross-purpose、key substitutionをtamper testで拒否する。
- `AUD-SEC-005`（SHOULD）: witness/observer/transparency roleを同一failure domainへ集中させない。

状態: FNV/mockと`experimental_crypto` SHA-256/Ed25519接続は`Implemented + Tested`だが未監査。
key ID/version、署名時点validity、effective revocation、rotation後の公開鍵history検証、
player/authority wire custodyのreference contractは`Implemented + Proven/Model checked + Tested`。
標準WebCrypto backend、非同期key-bound署名検証、non-extractable player key、IndexedDB restartと
旧seed migrationは`Tested locally + browser E2E`。Workerのcheckpoint配送認証はMoonBit canonical bytesに対する
標準WebCrypto + MoonBit dual verifierへ接続済みで、witness collection開始と各approvalにもunder-quorumを
正常に扱うpartial capabilityを要求する。producer/witness署名生成とpeer clientも交換可能な非同期signer、
標準WebCrypto、送信前producer再検証へ接続済みである。reference gameのitem精算、transfer、listing、cancelも
標準WebCryptoでowner proofを生成し、Workerで標準WebCrypto + MoonBit dual verifierを通す。reference gameの
checkpoint/journalはMoonBit所有のMerkle framingを標準WebCryptoへ渡し、browser sealed保存前とWorker replay
受理時にdual commitmentを要求する。origin receipt、ownership head、transfer、listing、checkpoint receiptの
派生IDもSQLite更新またはauthority応答前に両backendの一致を要求する。汎用open-world lineage proofの保存IDと
reference/open-worldのlineage decision、reference evidence dismissal certificateも同じdual gateを通す。opaque
evidence-source proposal/resolution envelopeもmessage/reference/case digestとsource署名のdual gateを通す。
open-world lineage bundleも各transferのauthority owner-key binding 2件とsender/recipient署名2件を
canonical transcriptとして抽出し、4件×transferを標準WebCryptoで独立再検証する。さらにcompact listing、
multi-asset checkpoint、lineageの全経路でauthority checkpointと全replay-witness attestationを同じ
certificate transcriptとして抽出し、状態変更前に標準WebCryptoで再検証する。lineage transition rootも
MoonBitが受信bundleから最大64件のbounded hash planを再生成し、検証済みanchorから
owner/version/event境界を追跡したうえで、hostが標準SHA-256で並列再計算する。さらにorigin receiptと
initial lineage root、authenticated-map membershipとpublic state rootも、MoonBit生成の最大4,224件の
依存hash planへ標準WebCryptoの実測digestを順に注入して同じ境界で独立再計算する。
replay-witness session manifestもgame manifest、authority、全roster、fault boundから独立再計算する。
一方、event/asset-delta rootの元になる全ログはcompact bundleに含めず、認証済み`n-f` replay witnessへ
意味論検証を委譲する。中央verifierはこれらを再計算したとは主張しない。
production profileでは全route/Queueを拒否するため、production security gate全体は`Partial`。詳細は
[鍵ライフサイクル契約](./key-lifecycle-ja.md)を参照する。

## 10. 受入条件

### 10.1 converge汎用library

次をすべて満たしたとき汎用層を受入可能とする。

1. game名・game固有数値・game state型が`src/audit/`の公開APIへ入っていない。
2. 不正policyからverified capabilityを構築できない。
3. checkpoint adapterが共通commitment全fieldを拘束する。
4. head exact-next、fork、gap、stale、boundary mismatchが証明・testされる。
5. Merkle/AuthMapの正常・改ざん・不存在proof testが通る。
6. `moon info`の公開interface差分が意図どおりである。

### 10.2 個別game実装

gameごとに次を定義しなければならない。

1. canonical manifestとversioning
2. actor/roster/trust anchor/fault bound
3. event schema、署名purpose、causal relation、可換性
4. deterministic replay kernelとroot計算
5. checkpoint/retention/appeal policy
6. peer finality条件とcentral escalation条件
7. asset生成・移転・revocation規則
8. client上のprovisional/final/rejected表現
9. storage/transport failure時のfail-closed動作
10. cost、latency、proof size、central replay率のKPI

### 10.3 現在の回帰guard

```sh
moon check --target all
moon test
just prove
just formal-check
pnpm --dir examples/cf-game-audit test
pnpm --dir examples/cf-game-audit typecheck
pnpm --dir examples/cf-game-audit deploy:dry
moon info && moon fmt
```

2026-08-05時点の基準値はMoonBit test、MoonBit prove、workerd testの直近成功出力を
source of truthとする。件数は機能追加で増えるため固定しない。

## 11. 未充足のproduction必須項目

優先順は次のとおり。

1. 監査済みcrypto、key custody、rotation/revocation
2. mobile observer/player SQLite DB、fsync/暗号化at-rest、外部署名credential接続
   （Cloudflare observer signing storeとIndexedDB referenceは実装済み）
3. remote witness/transparency socket fanoutと端末credential（pure retry/fork選択は実装済み）
4. 汎用inventoryのMerkle lineage pruning、appeal window、multi-asset checkpointのplayer-local DB接続
5. overlap mechanicなど実ゲームkernelの拡張とmanifest/wire migration
6. packet loss、partition、crash、Queue重複を含むfault-injection
7. Quintモデルを複数authority shard、pruning/appealへ拡張（bounded outbox、appeal、
   単一shardのauthority handoffと受信者pruningは完了。cross-shard移転とtransport fairnessの対応付けは未完）
8. 実プレイtelemetryとrollback納得感のplaytest

現時点ではprototypeの受理条件と局所的不変条件は強く検査されているが、production-readyという
仕様は満たしていない。

## 12. contract ledger

| source | expected claim | model/check | machine result | decision/lock |
| --- | --- | --- | --- | --- |
| `src/audit` | invalid policy、非exact head、late event、incomplete/conflicting closure、binding不一致ACK、非atomic seal、署名/quorum不足のdelivery、非収束vote mergeは受理不能 | MoonBit prove | 全goal成功 | `just prove-audit-core` |
| `src/audit/runtime` | capabilityなしclosure、不完全seal、ACK不一致、local restart欠損、peer retry飢餓/fork raceを防ぐ | runtime contract | 全suite成功 | `just test-audit-runtime` |
| `src/audit/layered` | arrival order/retryに依存せず、budget超過時は無変更 | runtime contract | 全suite成功 | `just test-audit-layered` |
| `src/x/game_audit/audit` | game finality、replay、open-world、asset、cooldown/objective/raid clear gateがfail-closed | MoonBit prove | 全goal成功 | `just prove-game-audit` |
| game runtime packages | game classifierと汎用classifierが等価 | bounded exhaustive test | 全組合せsuite成功 | `moon test src/x/game_audit/policy` |
| Cloudflare adapter | Queue成功だけでverifiedにならず、seal途中のfaultで部分commitせず、producer/witness認証失敗でsource/receiverを変更しない | workerd integration + pure metric/capability test | Worker/assets/Playwright suite成功 | `pnpm --dir examples/cf-game-audit test` |
| checkpoint transport | durable bounded outbox、retry、exact-parentによりnetwork安定後authorityがlatest epochへ到達する | Quint/TLC、2 peer・2 epoch、crash/drop/partition | 11,340 distinct states、反例なし。capacity gateを外すbroken modelも反例 | `just formal-check` |
| witness collection | producer/roster/quorum/expiry/fairnessなしにreadyやreceiver更新へ進まない | Quint/TLC、4 roster + 1 intruder | safety 30,720、liveness 19,456 distinct states、反例なし。2 broken gateは期待どおり反例 | `just formal-check` |
| witness source isolation | 同一sourceのinvalid floodは別sourceのquorum quotaを消費せず、client指定bucketを信用しない | workerd integration + local 20 run + remote単一egress20 run | HMAC secret欠落時503、local別source quorum 20/20、remote 429回復後quorum 20/20。異なるremote source間公平性は未測定 | `pnpm --dir examples/cf-game-audit bench:witness` |
| MoonBit JS shared verification | client/serverは同じMoonBit serializer/predicateからbounded planを生成し、serverはclient結果を信用せず再実行する。TypeScriptは標準暗号とI/Oだけを担当する | replay-witness manifest、origin/initial lineage、inventory record/AuthMap membership/non-membership、lineage transitionのWorker/browser共通serializer、independent/dependent digest plan executor、test-only TS reference | manifest、origin、membership、non-membership、lineage transitionの5経路はTested locally。missing-slotはbounded canonical compact CBORからsigned seal + authority/observer左辺を同じMoonBit capabilityへ束ね、標準WebCryptoとexact binding後だけshard-local Durable Object SQLite transaction callbackを呼ぶ。persist conjunctionとexact-key告発条件はMoonBit proof、asset遷移はQuintでmodel checked | `moon test src/{audit/authmap,x/game_audit/{inventory_origin,inventory_record,inventory_transition,inventory,witness_manifest,browser_bridge,worker}}` + `pnpm --dir examples/cf-game-audit test` |
| reference owner proof | item精算・二者transfer・listing・cancelは同じcanonical文を標準WebCryptoとMoonBitの両方が受理した場合だけ業務状態を更新する | `AssetOwnership.qnt` auth guard + WebCrypto/MoonBit相互運用test + workerd integration | Model checked + Tested locally。暗号強度そのものは未証明 | `just formal-check` + `pnpm --dir examples/cf-game-audit test` |
| reference checkpoint commitment | game replayは一度だけ行い、MoonBit所有のMerkle framingを使う標準WebCryptoとMoonBitがevent root/state/genesis/chain/envelope digestで一致した場合だけ保存する | pure async adapter + 0/1/odd/power-of-two/30/Unicode相互運用test + broken-backend negative control + workerd integration | Tested locally。既存replay/finality predicateはMoonBit proof対象、backend等価性と暗号強度は未証明 | `moon test` + `pnpm --dir examples/cf-game-audit test` |
| reference derived asset identity | origin receiptからownership head、transfer、listingまでのcanonical ID chainとcheckpoint receiptは標準WebCryptoとMoonBitが一致した場合だけSQLite更新またはauthority応答へ進む | pure sync/async ID adapter相互運用test + broken-backend negative control + workerd integration | Tested locally。既存ownership遷移はQuintでmodel checked、backend等価性と暗号強度は未証明 | `just formal-check` + `pnpm --dir examples/cf-game-audit test` |
| inventory lineage identity and adjudication | open-world lineage proofの保存ID、authority checkpoint + replay-witness certificate/session manifest、origin receipt/initial root、authenticated-map/public state root、4件×transferの内部認証、anchor-bound transition root、reference/open-world decision、reference dismissal、evidence-source proposal/resolutionは同期MoonBit backendと非同期WebCrypto backendが一致した場合だけ永続化する | MoonBit canonical authentication/manifest transcript + cached async WebCrypto verifier + Unicode framing/broken-backend negative control + workerd integration | Tested locally。lineage状態遷移はQuintでmodel checked。event/asset-delta意味論は`n-f` witnessへ委譲し、中央再計算は非要件。暗号強度は未解決 | `just formal-check` + `pnpm --dir examples/cf-game-audit test` |
| remote checkpoint/witness infrastructure | Worker、direct authority RPC、durable retry、replay Queue、両Secret、公開route | current `a3c07778-037d-40cf-b2e9-5ad55afdec91`、direct 20-run + deferred alarm smoke artifacts | Deployed + authority ACK 20/20、現行version direct/deferred各1/1 | [Cloudflare実測](./cloudflare-game-audit-ja.md) |
| production crypto | signature/hashが攻撃耐性を持つ | security audit未実施 | unresolved | audited backendなしにproduction claimを禁止 |
