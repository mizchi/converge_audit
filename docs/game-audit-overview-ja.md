# ゲーム監査prototypeの全体像

## 何を作ったか

このprototypeは、リアルタイム操作を中央サーバーの承認待ちにせず、あとから「その結果が正当な
操作列から生成されたか」を検証する。プレイヤーのローカルDB、同じencounter/matchにいるpeer、
低頻度の権威サーバーreplayを組み合わせる。

目的はブロックチェーンをゲームループへ入れることではない。署名済みevent、Merkle/authenticated-map
checkpoint、CRDTの順序非依存部分、deterministic game kernelを使い、中央の高価な再計算をsample、
challenge、高価値報酬、marketplace移転へ限定することである。

```text
client prediction / 即時演出
        │ signed intent・receipt・telegraph
        ▼
player-local event DB ── peer witness / observer certificate
        │ checkpoint + compact proof
        ▼
provisional result ── sample/challenge/high-value ── Cloudflare Queue
        │                                             │
        │ matching certificate                        ▼
        └──────── peer finality              deterministic central replay
                                                      │
                                                      ▼
                                       durable result / tradable asset
```

## ゲームモードごとの実装

| mode | 相互検証単位 | 現在のkernelと証拠 | 中央fallback |
| --- | --- | --- | --- |
| FF14型 1:N PvE | encounter | 予兆、入力receipt、複数AoE、位置、HP、生死、clear、loot | 全event graph、checkpoint三root、asset receipt rootを再計算 |
| LoL/Splatoon型 N:N PvP | match epoch | 同時move+attack、range、HP、team score、equivocation、`n-f` replay witness | referee checkpointと公開状態kernelを再計算 |
| 不規則open world | zone/encounter | 遅延seed、eligible-set seal、`n-f` registration observer、Merkle inclusion | sample/challenge/high-valueだけ完全PvE replay |

open-world v2では、audit planとsealを同じauthorityの署名だけでは信用しない。独立publisherの
transparency checkpointにplan digestと`plan -> seal` linkが含まれる2本のauthenticated-map proofを
要求する。transparency session、publisher key、checkpoint digestはbundle外の管理境界から固定する。

## 実装の層

| package | 責務 |
| --- | --- |
| `src/audit` | ゲーム非依存のcadence/retention、commitment射影、head分類、配送認証、vote quorumと形式証明 |
| `src/audit/merkle`, `src/audit/authmap` | compact inclusion/non-inclusion proof |
| `src/audit/layered` | watermark駆動のevent→micro→macro生成と二段inclusion proof |
| `x/game_audit/policy`, `checkpoint` | mode別presetと署名済みgame checkpoint adapter |
| `replay` | PvE/PvP deterministic kernelと完全transcript再生 |
| `attestation`, `witness_manifest` | `n > 3f`, `n-f` witness certificate |
| `open_world` | delayed sampling、observer anti-equivocation、seal、transparency publication |
| `wire` | canonical CBOR、version、byte/text/item/proof budget |
| `central_replay` | bundle外のtrusted boundaryと完全replayを結ぶcapability gate |
| `worker` | SHA-256/Ed25519 MoonBit bridge |
| `examples/cf-game-audit` | SQLite Durable Object、Queue、中央replay用idempotent outbox、検証済みitem生成記録、workerd実測 |

汎用contractと認証データ構造だけを `src/audit/` に置き、mode別の数値、replay規則、
witness rosterの選定・replay finality、asset生成は `src/x/game_audit/` に隔離している。

## 現在のゲーム別policy

同じ汎用アルゴリズムへ `src/x/game_audit/policy` が次の初期値を与える。event intervalは
rendering frameではなく監査leafの時間slotであり、画面更新やclient predictionをこの頻度へ
同期させる必要はない。

| mode | event | peer micro checkpoint | authority macro checkpoint | event / micro / macro retention | macro内leaf / 二分探索round |
| --- | ---: | ---: | ---: | --- | ---: |
| N:N adversarial PvP | 16 ms | 250 ms | 2 s | 60 s / 5 min / 1 day | 125 / 7 |
| 1:N cooperative PvE | 33 ms | 1 s | 15 s | 2 min / 10 min / 1 day | 455 / 9 |
| irregular open world | 50 ms | 2 s | 30 s | 5 min / 1 h / 7 days | 600 / 10 |

たとえばPvEで検証latencyがmean 100 ms、p99 244 msなら、一様到着近似の平均finalityは
7.6 s、保守的なp99上限は15.244 sになる。event leafを保持している2分間は33 ms単位、
その後10分までは1 s単位、1日までは15 s単位で不一致を局所化できる。これらはpresetであり、
実測latency、appeal window、item価値、保存費用からgame側で調整する。

## 現在の機械的な裏付け

- MoonBit: `moon test`の全suiteが成功。件数はCIの実行ログをsource of truthとする。
- Why3 + Z3: `just prove`で設定済みの全proof obligationが成功。
- Quint / TLC: `just formal-check`で全正常modelに反例がなく、全破損modelで期待した反例を検出。
- Cloudflare workerd integration: Worker、static asset、Playwrightを含む全suiteが成功。件数はCIの実行ログをsource of truthとする。
- local witness collection 20 run: hostile sourceの8件拒否後9件目429、別sourceの3/4 quorumは20/20成功。
  peer GET + local sign + POSTはmean 33.471 ms / p95 40.808 ms、3 approval wallはmean
  100.440 ms / p95 110.266 ms、clean seal pathはmean 160.867 ms / p95 191.552 ms。
- Cloudflare remote: direct authority RPC、durable retry、witness collection buildをversion
  `a3c07778-037d-40cf-b2e9-5ad55afdec91`としてdeploy済み。東京clientから全3 modeの`apac-ne`、
  PvPの`wnam`/`weur` hintを各20 run測り、公開pull、ローカル署名、公開submit、3/4 quorum、sealは
  100/100成功した。clean accepted-seal pathは`apac-ne`でmean 0.744〜0.865秒 /
  p95 1.238〜1.348秒、PvP `wnam`でmean 1.555秒 / p95 1.983秒、`weur`でmean 1.831秒 /
  p95 2.472秒だった。PvP `apac-ne`のauthority ACK追跡は20/20成功し、seal開始からACKまで
  mean 0.729秒 / p95 1.003秒、seal応答後の観測差はmean 29.613 ms / p95 35.884 msだった。
- PvE-v2 asset evidence付きopen-world小規模run: 7,045-byte bundle、enqueue 8.539 ms、Queue delivery
  1,114.007 ms、Queue待ちを除くDO内検証52 ms、保存後の出品照会20回はmean 2.096 ms / p95 4.095 ms。

`Proven`は`.mbtp`へ書いた純粋predicateと数学整数の範囲を表す。署名の偽造困難性、hash衝突耐性、
machine integer overflow、disk/network liveness、ゲームルールの完全性を証明した意味ではない。

初回の逐次/並列比較から、witness fanoutは並列を実装要件とする。clean pathを使うと2秒PvP macroの
東京→`apac-ne` event→accepted-sealは、一様到着近似でmean約1.744秒、保守的な
`macro interval + measured p95`で約3.238秒になる。これは描画・入力の待ち時間ではなく、rankや報酬を
確定するsettlement budgetとして使う。ただし単一client・単一egress、best-effort hint、各20 sampleの
baselineなので、全地域SLAや異なるsource間の公平性は未保証である。

## ゲームとして自然に見せる方法

操作、hit marker、回避、VFXはclient predictionで即時に見せる。監査待ちはプレイを止めず、結果の
重さにだけ反映する。

- 通常戦闘: 即時表示し、短いappeal window中はprovisional。
- rank/高価値drop: checkpoint後に確定。
- marketplace: central replayで生成過程を検証し、transfer後はauthority checkpoint、`n-f` replay
  witness、origin receipt、current-owner/versionのauthenticated-map proofを検証する。Workerはassetごとの
  inventory headをexact parent・epoch前進・owner/version整合でのみ更新する。
- このlisting fast pathはtransfer event列そのものを中央で毎回replayせず、manifestに拘束された
  `n-f` witness certificateを信用する。challenge、高価値、witness forkでは該当assetのtransition sliceを
  取得して既存`InventoryIndex`で中央replayする経路が次段階になる。
- reference PvE Workerではorigin/transferの後発rejectionをasset単位の未解決revocationとして索引化し、
  descendant listingをquarantineする。appealでlineageを再計算しても旧listingは自動復活しない。
- 汎用open-world inventoryはverified origin/current owner headと、challenge時にbounded sliceで登録した
  中間transferの後発rejectionをrevision付きで索引化し、未解決件数が0になるまでlistingとhead更新を
  拒否する。通常fast pathはtransfer列を送らず、slow pathは保持済みanchorから最大64件だけを送る。
  外部arbiter署名付きdecisionと時間制appeal windowは実装済みであり、期限切れrevokeは自動復活せず
  fail-closedのまま`expired`として扱う。256件到達後のMerkle pruning proofは未実装である。
- 同じparent/epochにある1〜64 assetは、共有checkpoint/witness certificateとcanonical proof列を使う
  multi-asset checkpointで一括更新できる。Durable Objectは全CAS前提とrevocationをtransaction内で再確認し、
  head/history/idempotencyをatomicにcommitする。途中fault、一件だけstale/revoked、異なるpayloadでのretryは
  全件rollbackまたは拒否になる。
- certificate不足: cheat確定ではなく、報酬保留と中央replayへの昇格。

予兆AoE、projectile travel、charge/release、parry window、capture/hold、seed固定waveは監査と相性が
よい。1 frameのlast hit、chaotic rigid body、clientだけが持つhidden informationから不可逆な資産を
直接生成する設計は避けるか、権威サーバー境界へ残す。

## 残ロードマップ

prototypeのprotocol骨格は通ったが、production完成ではない。優先順は次のとおり。

1. 配送以外のWorker経路を含む監査済み暗号backend、authority private-key custody、zone/epoch委任key、rotation。
   browser custodyとcheckpoint配送の標準WebCrypto + MoonBit dual verificationまでは実装済み。
2. transparency headとwitness certificateのpersistent remote socket、端末credential、fork alert。
   pure bounded fanout/retry/multi-peer response選択と、SQLite lease + bounded HTTP loopbackは実装済み。
3. Cloudflare observer signing storeをdevice/mobile SQLiteへ移植し、暗号化at-rest、外部署名credential、
   外部裁定システムへ接続する。server-side Durable Object SQLite referenceは実装済み。
   player-local論理DB、共通host contract、Node SQLite/IndexedDBのatomic seal/restart/ACK復元と
   ACK済みprefix pruning/durable anchor、active/resolved evidence hold registry、署名済みhash-chain
   hold envelope、source別durable cursorとatomic apply、件数/byte/timeout/受信deadline付きsingle-page
   polling、durable poll schedule/lease/attempt fencing/指数backoff/restart回復、operationalな
   `expired`/`escalated`停止は実装済み。active holdは自動解決しない。reference PvE originでは署名済み
   holdを裁定前caseへ提出し、exact case ID付きarbiter certificateでupholdまたはdismissするWorker接続まで
   実装済み。dismissalはlineageを変更せず、resolution noticeをsourceが再検証・再署名し、既存inbox pollerで
   player-local holdへ適用するrelayも実装済み。source workerはauthorityと別deployのCloudflare DOとして、
   credential署名poll、SQLite lease/attempt fencing/指数backoff/alarm、publish前exact envelope保存と
   crash後同一再送まで実装済み。case自動提出、production roster rotation、外部signer serviceの実deployment、
   transfer case adapterは未実装。
4. 汎用inventoryへMerkle lineage pruningを追加し、実装済みmulti-asset checkpointを
   player-local DBへ接続して、risk-adaptive sampling/Queue backpressureを追加する。
5. peer同士の直接中継、overlap mechanicなど実ゲームkernelの拡張。
   phase分離boss HP/player attack/cooldown、確定済みraidのloot kernelとそのwire・中央再生、PvP cooldown/capture
   objective/fixed-step projectile/team vision gate/sealed stateの遅延revealのreferenceと、
   sealed epochを運ぶPvP wire v2の中央再生とworker DO経路は実装済み。
6. packet loss/partitionを含むnetwork impairment試験、tail latency、実プレイテスト。
7. Quintモデルを複数authority shard、pruningへ拡張。bounded outbox、lineage appeal lifecycle、
   evidence hold→case→uphold/dismiss certificate handoffは実装・broken model反例確認済み。

head propagationの最小Quintモデルは追加した。durable outbox、最古未ACKのretry、exact-parentがあれば、
networkが最終的に安定する公平な実行でauthorityがlatest epochへ到達することを有限状態で確認した。
一方、任意peer/epoch数、witness quorum、Byzantine送信者、実際のDB/transportへの対応付けは未検証である。
observer anchor headについては、Node replicaのSQLite保存とHTTP pull gossipで、partition後の収束と
二重署名のfork証拠をテストで確かめた（`examples/node-audit-runtime`）。
`n - f`のwitness cosignで、二重署名された2つのheadが両方証明されないこともテストで確かめた。

## 実行入口

```sh
just check-all
just test
just prove
just formal-check
just test-cf-game-audit
just check-cf-game-audit
just build-cf-game-audit
```

詳細は[研究とアーキテクチャ](./research-and-architecture-ja.md)、
[実装が満たすべき要求仕様](./game-audit-requirements-ja.md)、
[ゲーム表現と予兆設計](./telegraph-game-design-ja.md)、
[open-world選択的監査](./open-world-audit-ja.md)、
[Cloudflare実装と実測](./cloudflare-game-audit-ja.md)を参照する。
