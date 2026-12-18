# 公開状態 PvP epoch と N:N 相互検証

この文書は、`src/x/game_audit/replay` の公開状態 PvP kernel、
`src/x/game_audit/pvp_session` の replay witness、`wire` / `central_replay` / Cloudflare
Queue までの接続を記録する。対象は LoL や
Splatoon のゲーム全体ではなく、配送順に依存しない短い audit epoch の最小モデルである。

## Source of truth と不変条件

実行時仕様は `pvp_epoch.mbt`、論理 gate は `audit/pvp_epoch.mbt[p]`、外部から構築可能な
capability は生成済み `.mbti` を source of truth とする。v1 の主要不変条件は次である。

1. 受理コマンドは、生存中、epoch 内、referee receipt の期限内、移動上限内、arena 内である。
2. 同じ `(player, tick)` に異なる二つの authenticated command があれば、その player は
   epoch 全体で equivocator となり、全コマンドが不受理になる。
3. 各 tick は「全移動を同時適用」「移動後の位置で全攻撃を判定」「全 damage と team score
   を同時確定」の三相で処理する。入力配列やネットワーク配送順は勝敗を決めない。
4. 正の score は、敵の有効な攻撃によって target が `hp > 0` から `hp == 0` へ遷移した
   ときだけ、一撃破につき相手 team へ一度加算する。既に死亡した target は再得点にならない。
5. checkpoint は referee、session、epoch、parent、witness-policy manifest、event root、
   public-state root、no-asset root、hidden-state 不在のすべてに一致しなければならない。
6. honest witness 用 API は、上記 checkpoint と deterministic replay から得た
   `PvpEpochResolution` が一致する場合だけ replay-witness 署名を作る。

`CheckpointReplayMatch` と `PvpEpochResolution` は private field を持つ capability であり、
呼び出し側が単なる `true` を replay 成功として注入することはできない。一方、Byzantine
witness は自分の秘密鍵で虚偽へ署名できる。このため certificate の安全性は、commit 済み
witness roster に対する `n > 3f` と `n-f` quorum、および最大 `f` の故障仮定に依存する。

## Protocol

```text
player command ──player signature──▶ AuthenticatedEvent
      │                                    │
      └──────── referee receipt ───────────┘
                         │
              canonical transcript set
                         │
       simultaneous move → attack → damage/score
                         │
        game manifest + witness-policy manifest
                         │
             referee-signed exact checkpoint
                         │
              PvpEpochResolution / replay match
                         │
          n-f replay-witness signatures → certificate
```

player command は `match_id`、`epoch`、直前 checkpoint digest、tick、player、移動先、
任意の攻撃 target を署名対象に含む。移動と攻撃を一つの sampled command にしたため、
プレイヤーは「動くか攻撃するか」を監査形式の都合で選ばなくてよい。referee receipt は
入力 digest と受信 tick を署名し、client clock の完全同期ではなく公開 late window を
検証する。

完全 transcript は command/receipt digest の集合から Merkle root を作る。同じ完全集合なら
順序を変えても root と結果は同じである。欠落検出は checkpoint root と witness が保持・gossip
した receipt に依存するため、transport/storage が完全 transcript を復元する責務は別に残る。

中央検証用の version 1 bundle は referee peer id、署名済み checkpoint、PvP config、team/player
roster、witness roster と fault bound、署名済み command/receipt、replay-witness attestation を
canonical CBOR で運ぶ。受信側は信頼済み job の session、referee key、checkpoint digest と照合し、
全 event を audit adapter で認証してから同じ kernel を再実行する。最後に commit 済み roster の
`n-f` 署名が集まった場合だけ `verified` を返す。bundle 自身から期待境界を推測しない。

## 面白さを毀損しにくい使い方

audit tick を render frame と同一にしない。クライアントは高頻度に prediction と補間を行い、
監査には粗い position sample、attack intent、objective event だけを残す。hit marker、塗り、
撃破演出は provisional に即時表示し、certificate 待ちで入力を止めない。監査不成立時に保留する
のは rank、報酬、market 移転など不可逆な結果である。

この kernel では移動が攻撃判定より先に確定する。したがって、FF14/Splatoon 型の予兆や射程表示
に対して、期限内にクライアントが回避入力を出せば移動後の位置で外れたことを再現できる。
相打ちは両 team の得点になり、ネットワークで先に届いた側を勝者にしない。

個人 last-hit は v1 に入れていない。同時 batch に人工的な全順序を入れると、同じ入力集合でも
tie-break がゲーム感覚に影響するためである。必要なら team objective、assist share、事前 commit
済み projectile impact tick など、配送順以外の規則を manifest に追加する。hidden state、fog of
war、未公開 projectile は peer へ配らず、visibility-filtering referee の責務に残す。

## Fixed-step projectile

`PvpProjectileRule` を指定すると、攻撃は `attack_range` 内の即着弾ではなく projectile の発射になる。
速度、最大飛行 tick 数、当たり半径は game manifest に入り、manifest は `public-pvp-epoch-kernel-v3`
になる。規則を指定しない v1/v2 の manifest と public state は従来と同じ bytes のままである。

各 tick は「移動、発射、全 projectile の 1 step 前進、damage/score、objective」の順に解決する。
発射位置は射手の移動後の位置で、target 指定は左右の向きだけを決める。projectile は毎 tick
`speed` だけ進み、その tick の掃引区間を `hit_radius` だけ広げた範囲に生存中の敵がいれば、
始点に最も近い 1 人に当たる。距離が同じなら canonical roster 順の先頭を選ぶ。当たり判定は
tick 開始時の HP で行うため、同じ tick の複数 projectile の処理順は結果を変えない。当たり判定は
`@audit.pvp_projectile_hits` に分離し、味方と死亡者に当たらないことを proof で固定した。

hit は client のメッセージではなく、署名済み command から再生した公開位置だけで決まる。
target は掃引区間から出れば回避でき、client が命中を主張する経路はない。エポック終了時に飛行中の
projectile は public state root に入るので、referee が黙って消すと checkpoint が一致しない。
飛行中の projectile は `PvpEpochResolution::in_flight_projectiles` で取り出し、次エポックの
`initial_projectiles` に渡すと飛行を続ける。持ち越した projectile は roster の初期位置と同じ公開入力で、
次エポックの game manifest に入る。owner と team の一致、arena 内の位置、向き、残り tick、前の
エポックで撃たれたこと、重複がないことを検査し、外れたら `InvalidInitialProjectiles` で拒否する。
前の checkpoint の飛行中集合と一致するかは、roster の初期位置と同じく呼び出し側が照合する。

## Team vision gate

`PvpVisibilityRule` を指定すると、攻撃は攻撃者の team が target を見ていた場合だけ有効になる。
見えているとは、tick 開始時点で生存中の味方の誰かが target から `vision_radius` 以内にいることである。
client が target を選んだときに見えたのは移動前の状態なので、同じ tick の移動後の位置では判定しない。
半径は game manifest に入り、manifest と public state は v4 になる。v1〜v3 の bytes は変わらない。

見えない target への攻撃は damage を与えず、projectile も発射せず、cooldown も消費しない。違反者には
記録しない。遅延のある client が直前まで見えていた敵を狙うのは正当な操作だからである。発射済みの
projectile が見えない敵に当たるのは、公開状態の再生で決まるのでそのまま有効にする。判定は
`@audit.pvp_target_visible` に分離し、生存中の味方だけが視界を与えることを proof で固定した。

この gate が保証するのは、referee が filter したはずの情報を wallhack で得ても、damage、撃破 score、
それに続く報酬へ変えられないことである。位置そのものを peer から隠すことは保証しない。public state
root はエポック終了時の全員の位置を含み、witness は transcript 全体を再生する。位置を sealed state に
移して team ごとの view と遅延 reveal を入れる作業は残っている。

## Sealed state と遅延 reveal

`PvpSealingRule { reveal_delay_epochs }` を指定すると、位置と飛行中の projectile が public state root から
外れる。代わりに referee の nonce で salt した commitment を checkpoint の `hidden_state_commitment` に
入れる。nonce を入れるのは、arena が狭いと位置の組み合わせを列挙して digest から逆算できるからである。
HP、score、違反者は public のまま残す。撃破は score から分かるので、HP を隠しても得るものが少ない。
manifest と public state は v5 になる。

エポック e の sealed state は、エポック e+N（N は `reveal_delay_epochs`）から全員に公開してよい。
判定は `@audit.pvp_sealed_reveal_allowed` に分離し、N が 1 以上であることと、進行中のエポックは
公開できないことを proof で固定した。`PvpEpochResolution::reveal_epoch` と `reveal_allowed` で
公開してよい時期を読める。witness による replay と不可逆な結果の確定は、後述の session と worker で公開後にだけ行う。
N を小さくすると隠す意味が薄れ、大きくすると報酬の保留が延びる。

2 エポック目以降は、manifest に初期位置を平文で入れず、前のエポックの commitment を入れる。kernel は
渡された初期位置、持ち越した projectile、前のエポックの nonce から commitment を再計算し、前の
checkpoint の値と一致しなければ `InitialSealMismatch` で拒否する。nonce は公開まで秘密なので manifest
には入れない。最初のエポックの初期位置（spawn 地点）は従来どおり平文で manifest に入る。

sealed エポックの witness session と witness 署名は、`current_epoch` を渡して reveal 時期に達したときだけ
作れる。`current_epoch` を渡さない呼び出しは早すぎるものとして拒否する。transcript と nonce を公開する
ときは `release_pvp_sealed_state` を通す。これは reveal 時期、nonce が commitment を開けること、transcript
が checkpoint の event root と一致することを検査し、非公開フィールドの `PvpSealedRelease` を返す。sealed
transcript を運ぶ transport はこの型だけを受け取る前提である。時期の検査を最初に行うので、早すぎる要求は
ほかの検査結果を知ることができない。

sealed エポックの dispute replay は PvP wire v2（`PvpReplayBundleV2`）で運ぶ。v2 は v1 の項目に、
cooldown、objective、projectile、持ち越し弾、visibility の規則と、sealing（遅延、nonce、初期 seal）を足した
12 項目の CBOR 配列である。v1 の encoder と decoder は変えず、版の違う bundle は互いの decoder で拒否する。
sealing を含む bundle は `encode_sealed_pvp_replay_bundle_v2` だけが作れる。nonce は `PvpSealedRelease`
から取り、bundle の署名済み command の digest 組がその release の transcript と一致しないと拒否する。初期 seal
は前エポックの release（`sealed_epoch` が 1 小さいもの）の nonce と commitment から作る。中央の
`verify_pvp_replay_bundle_v2` は全規則と sealing で再生し、checkpoint の hidden commitment を nonce で開け、
`current_epoch` が reveal 時期に達していないと witness session を作らない。worker bridge は
`audit_verify_pvp_replay_bundle_v2` を export し、reveal 前の拒否は `complete: false` の
`sealed_state_not_revealed` として返す。worker の Durable Object は bundle の先頭で v1 と v2 を振り分け、
v2 の検証には replay job の head epoch を `current_epoch` として渡す。reveal 前の job は拒否として記録する。
head が reveal 時期に進んでから要求し直すと、idempotency key が変わるので別の job として検証される。

reveal 後の配布は worker DO が受け持つ。運営者が `POST sealed-releases` に sealed の v2 bundle を出すと、DO は
head epoch を `current_epoch` として bundle を全部再生し、witness の `n-f` 証明書まで検証する。reveal 前なら
409 で拒否し、sealed でない bundle は 422 で拒否する。通った bundle はエポックごとに 1 つだけ保存し、別の
bundle が来たら衝突として拒否する。保存した bundle は WebSocket の全 peer に `pvp_sealed_release` として流す。
あとから接続した peer は認可なしの `GET sealed-releases?epoch=N` で取れる。bundle に transcript、nonce、
witness 署名が入っているので、受け取った peer は `audit_verify_pvp_replay_bundle_v2` で自分で検証できる。
peer 同士の直接の中継は持たず、配布は DO を起点にする。

event root は署名済み event の digest から作るので、署名鍵を持たない peer は digest から command の中身を
総当たりできない、という前提を置いている。

## 計算量と resource bound

player 数を `P`、witness 数を `W`、epoch tick 数を `T`、command evidence 数を `A` とすると、
現在の replay は概ね `O(A log A + P log P + W log W + T*P)` 時間、
`O(A + P + W)` メモリである。`A log A` は canonical transcript digest の整列を含む。
projectile 規則を指定した場合は、飛行中の各 projectile が毎 tick 全 player を走査するので、
最大飛行 tick 数を `R` として `O(A*R*P)` が加わる。飛行中の projectile は発射された attack
以下の数なので、メモリの上限は変わらない。下の benchmark は projectile なしの値である。
kernel 内で `P <= 64`、`W <= 64`、`T <= 256`、`A <= 4096`、識別子256文字、座標・HP・score
の上限を検査する。arena 外の座標は差分を計算する前に拒否し、整数 overflow を避ける。

2026-08-04 のローカル MoonBit benchmark（FNV/mock、署名済み capability の生成は測定外）:

| workload | benchmark batch | 1 epoch換算 |
| --- | ---: | ---: |
| 8 players × 16 ticks = 128 commands | 20 replay / 10.79 ms | 約 0.540 ms |
| 64 players × 16 ticks = 1024 commands | 5 replay / 22.62 ms | 約 4.524 ms |

これは production SHA-256/Ed25519、wire decode、DB、network、Queue を含まない kernel 値である。

同日の local workerd 小規模 run（8 heads、4 contenders、2 DO × 2 heads）では、3,546-byteの
実署名 bundleが`verified`へ到達し、Queue待ちを除くDO内decode・署名検証・replay・3/4 quorumは
36 msだった。enqueueは6.370 ms、deliveryは1,045.876 msで、後者は1秒のQueue batch timeoutに
ほぼ支配される。単発runなので分布値ではない。

2026-08-05の初回東京→`apac-ne` hint比較では、3 peerの公開pull・端末内署名・submitを並列化した
quorum wallがmean 1,093.013 ms / p50 940.130 ms、逐次版がmean 2,467.038 ms /
p50 2,651.699 msだった。したがってquorum fanoutは並列にする。旧p95列は旧floor-index計算で
20 sampleのmaxになっていたため、tail設計には使わない。

比較条件を揃えた後続20 runでは、collection開始から並列quorum、sealまでのclean pathが
`apac-ne` mean 744.074 ms / p95 1,238.188 ms、`wnam` mean 1,554.724 ms /
p95 1,983.401 ms、`weur` mean 1,830.777 ms / p95 2,472.400 msだった。2秒macro epochと
pipelineした東京→`apac-ne`のevent→accepted-sealは、一様到着近似でmean約1.744秒、
`macro + measured p95`で約3.238秒である。これはrank/報酬のsettlement budgetであり、hit markerや
次epochの入力を待たせる時間ではない。単一client・単一egress、各20 sampleなので、異なる実peer間の
source fairnessや全地域SLAは未保証である。

## Reconciliation ledger

| Claim | Authority | 状態 |
| --- | --- | --- |
| 受理コマンドは公開 tick/move/receipt 制約を満たす | MoonBit proof contract | Proven |
| 正の score は敵対 damage による alive-to-defeated 遷移を要求する | MoonBit proof contract | Proven |
| cooldown内の再攻撃はdamageを発生せず、違反player IDがpublic state rootへ入る | MoonBit proof + replay regression | Proven + Tested |
| capture objectiveは生存teamが単独占拠したtickだけ加点する | MoonBit proof + replay regression | Proven + Tested |
| projectileは掃引区間内の生存中の敵にだけ当たり、規則はmanifest、飛行中の弾はpublic stateへ入る | MoonBit proof + replay regression | Proven + Tested |
| 飛行中の弾は次エポックのmanifestへ束縛して持ち越し、偽造した弾は拒否する | replay regression tests | Tested |
| 攻撃はtick開始時に生存中の味方が見ていたtargetにだけ有効になり、視界半径はmanifestへ入る | MoonBit proof + replay regression | Proven + Tested |
| sealed epochの位置と飛行中の弾はpublic rootに入らず、nonceで塩付けしたcommitmentとcheckpointが一致しないとfinalizeしない | replay regression tests | Tested |
| sealed stateはreveal遅延N以上経ったエポックからだけ公開でき、進行中のエポックは公開できない | MoonBit proof + regression | Proven + Tested |
| 次エポックのsealed startは前checkpointのcommitmentと一致しないと拒否する | replay regression tests | Tested |
| sealed epochのwitness署名とtranscript公開はreveal時期より前に作れない | private release type + session regression | Tested |
| sealed bundleはreleaseのnonceとtranscriptからだけencodeでき、中央再生はreveal時期前に拒否する | wire v2 + central replay regression | Tested |
| worker DOはheadがreveal時期に達するまでsealed bundleをverifiedにしない | workerd Queue integration | Tested locally |
| sealed releaseはreveal後だけ保存・配布し、WebSocketの全peerと公開GETへ同じbundleを出す | workerd integration | Tested locally |
| 同じ transcript 集合の配送順で public state/root が変わらない | replay regression tests | Tested |
| 同一 player/tick の異なる command は epoch 全体で無効 | replay regression tests | Tested |
| replay 前に honest witness 署名を作れない | private capability + session tests | Tested boundary |
| `n > 3f`, `n-f` certificate は故障上限内で honest witness を含む | witness proof contract | Proven |
| bounded bundleの全event、checkpoint、witness署名を中央で再検証する | wire/central replay/real-crypto tests | Tested locally |
| PvP Queue jobがreplayと`n-f` certificate後だけ`verified`になる | workerd Queue integration | Tested locally |
| hidden information cheat を peer replay だけで防げる | 対象外 | Not guaranteed |
| LoL/Splatoon の完全な物理・projectile・visibilityを検証する | cooldown/capture objective/fixed-step projectile、epoch間のprojectile持ち越し、team vision gate、位置のsealed stateと遅延revealのkernelは実装。reveal時期までのwitness拒否と公開用release型はsessionに、sealed epochを運ぶwire v2と中央再生はcentral replayに実装。worker DOはhead epochでreveal時期を判定し、reveal後のbundleを全peerへ配布する。peer同士の直接中継は未実装 | Partially met |
| remote peerからwitness署名を収集して失効を管理する | 公開pull、端末ローカル署名submit、durable collection、deadline、per-source rate limit、apac-ne/wnam/weur各20-run benchmark | Tested locally + remote E2E / push・端末retry・global fairnessはPending |

次はremote witnessへのoutbound push/global fair queue、
appeal windowまでのtranscript保持、監査済み暗号backendを接続する。
