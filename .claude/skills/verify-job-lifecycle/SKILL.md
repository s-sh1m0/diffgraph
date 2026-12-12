---
name: verify-job-lifecycle
description: 解析ジョブのライフサイクル（POST /api/analyze → job.Queue → Worker.process → done / error）を TLA+ でモデル検査し、「done なら analysis_id がある」「done / error から戻らない」「ジョブが pending / running のまま取り残されない」を、ワーカー複数本・タイムアウトのすべての順序で確かめる。backend/internal/infra/job/、usecase/analyze_pr.go、store/job_repo.go のジョブ状態更新を変えたとき、ジョブが「解析中…」のまま終わらない不具合を調べるときに使う。
---

# verify-job-lifecycle

## 何を保証するか

解析ジョブは、HTTP リクエスト（`AnalyzePRUseCase.Execute`）と複数のワーカー goroutine（`Worker.process`）が DB の `jobs` 行を書き換えて進む。フロントは `GET /api/jobs/:id` を 1.5 秒ごとにポーリングし、`done` になったら `GET /api/graph/:jobId` を呼ぶ。テストでは、ワーカーの並行実行とタイムアウトがどの順序で起きるかを網羅できない。そこで `spec/JobLifecycle.tla` に、その順序をすべて試すモデルを置いている。

| 性質 | 一文で | 破れたときの害 |
|---|---|---|
| `DoneHasAnalysis` | `done` のジョブには `analysis_id` がある | `/api/graph` が 409 を返し、フロントはポーリングを止めたまま「グラフの読み込みに失敗しました」になる |
| `TerminalStays` | `done` / `error` のジョブは別の状態に戻らない | 完了したジョブが「解析中…」に戻ったり、成功が失敗に化けたりする |
| `Quiescent` | 動いている処理が何もないとき、`pending` / `running` のジョブは残っていない | フロントが「解析中…」を出したまま、ポーリングを永久に続ける |
| `Settles` | 投入されたジョブは、いつか `done` か `error` になる | 同上（`Quiescent` の時間版） |

## 現在の結果（baseline）

`spec/baseline.txt` に記録してある。最後に確認したのは 2026-12-13、コミット `0ab9885`（同期コミットの節を参照）。

- `Safety`（`TypeOK`, `DoneHasAnalysis`, `TerminalStays`）: **PASS**。12,190 状態を全探索した
- `Progress`（`TypeOK`, `Quiescent`, `Settles`）: **FAIL Quiescent**。未修正の発見 F1

### 発見 F1: done の書き込み直前にタイムアウトすると、ジョブが running のまま残る

TLC の反例（10 ステップ）を、コードの言葉で書くと次のとおり。

1. ユーザーが PR を投入する。`Execute` が `pending` のジョブを保存して `Enqueue` する（`usecase/analyze_pr.go:86-89`）
2. ワーカーが受け取り、`UpdateStatus(running)` を書く（`infra/job/worker.go:144`）
3. 解析パイプラインが成功し、`w.analyses.Save` が成功する（`worker.go:233`）
4. `UpdateAnalysisID` が成功する（`worker.go:238`）
5. ここで、ジョブ単位のタイムアウト（`worker.go:121` の `context.WithTimeout`、既定 1800 秒）が切れる
6. `UpdateStatus(ctx, done)`（`worker.go:242`）が、切れた ctx のせいで失敗する。エラーはログに出るだけで、`fail()` も呼ばれない
7. ジョブは `running` のまま、誰も触らなくなる。サーバを再起動して `MarkStaleJobsError` が走るまで、フロントは「解析中…」を出し続ける

`fail()` は `context.WithoutCancel` で ctx 切れの影響を受けないようにしてある（`worker.go:132`）。しかし、成功側の最後の書き込みにはその手当てがない。窓は狭く、1800 秒ちょうどで終わる解析でしか起きないが、起きると利用者にはまったく回復手段がない。サーバのシャットダウン（親 ctx のキャンセル）が同じ窓に当たった場合も、再起動までは同じ状態になる。

直し方の候補（product コードはユーザーの依頼があるまで変えない）: `UpdateStatus(done)` も `fail()` と同じく `context.WithoutCancel` + 短いタイムアウトで書く。直したら、モデルの `MarkDone` から `IF expired[w] THEN status ELSE` を外し、`check.sh` が `Progress: PASS` になるのを確かめてから baseline を更新する。

## 実行

```bash
.claude/skills/verify-job-lifecycle/scripts/check.sh            # Safety と Progress（数秒）
.claude/skills/verify-job-lifecycle/scripts/check.sh Safety     # 片方だけ
```

- 必要なもの: Docker。`eclipse-temurin:21-jre` の中で TLC を動かす。`tla2tools.jar` v1.8.0 は、初回に `~/.cache/diffgraph-tla/` へ取得し、sha256 を照合する
- 出力は設定ごとに 1 行で、`Safety: PASS (baseline どおり)` か `... <-- 変化` の形。すべて baseline どおりなら exit 0、どれかが変わったら exit 1
- TLC の全出力（反例のトレースを含む）は `.verify-artifacts/formal/<日時>/<設定>.out` に残る
- 反例やモデル全体の動きは、pstack の `/statechart` スキルで読む。違反を最短経路として平易な言葉に直し、通った場合はモデルの状態遷移図を描く

## 変更がこの検証に関係するか

次のどれかを変えたら、関係する。

| モデルのアクション | 対応するコード |
|---|---|
| `SubmitCached` | `usecase/analyze_pr.go` `Execute` のキャッシュヒット分岐（`:62-76`、`done` + `AnalysisID` で `jobs.Save`） |
| `SubmitSave` / `Enqueue` | `usecase/analyze_pr.go:79-89`（`pending` を保存してから `queue.Enqueue`）、`infra/job/queue.go` `Enqueue`（満杯ならブロック） |
| `Recv` | `infra/job/worker.go` `Run`（`:99`）と、`process` 冒頭の `context.WithTimeout`（`:121`） |
| `MarkRunning` | `worker.go:144`（失敗はログのみ） |
| `PipelineOK` / `PipelineFail` | `worker.go:149` の `FindByID` 〜 `CollectDiffFiles` まで。失敗は `fail()` |
| `SaveAnalysis` | `worker.go:233` |
| `SetAnalysisID` | `worker.go:238` |
| `MarkDone` | `worker.go:242`（失敗はログのみ） |
| `Fail` | `worker.go:124-136` の `fail()`（`WithoutCancel` + 5 秒） |
| `Expire` | `worker.go:121` のジョブ単位タイムアウト |
| 性質 `DoneHasAnalysis` の根拠 | `usecase/get_analysis.go:48`（`done` でも `AnalysisID == ""` なら `ErrJobNotReady`） |
| 性質 `Quiescent` の根拠 | `frontend/src/hooks/useJobStatus.ts` の `refetchInterval`（`done` / `error` 以外は 1.5 秒ごとに再取得） |

ジョブの状態を書く場所を足す・消す・順番を変える、ctx の扱いを変える、キューの実装を変える（ブロックしない送信、ドロップ、再投入など）、ワーカーの終了条件を変える。こうした変更は、すべてモデルの更新が要る。`setPhase`（`UpdatePhase`）は進捗表示だけで状態に影響しないので、モデル化していない。

## 同期コミット

- 最後に、モデルがコードを正しく写していると確認したコミット: `0ab9885`（対象ファイルの最終変更は `4712180`）
- 対象ファイル: `backend/internal/infra/job/worker.go`、`backend/internal/infra/job/queue.go`、`backend/internal/usecase/analyze_pr.go`、`backend/internal/usecase/get_analysis.go`（`GetGraph` / `GetDiff` の判定）、`backend/internal/infra/store/job_repo.go`（`UpdateStatus` / `UpdateAnalysisID`）
- 対象ファイルに、この同期コミット以降の変更があるかを調べる:

```bash
git log --oneline 0ab9885..HEAD -- backend/internal/infra/job/worker.go backend/internal/infra/job/queue.go backend/internal/usecase/analyze_pr.go backend/internal/usecase/get_analysis.go backend/internal/infra/store/job_repo.go
```

- 何か出たら、上の対応表に照らしてモデルを読み直す。モデルがその時点のコードを正しく写していると確認できたときだけ、同期コミットをそのコミットに進める（この節と「現在の結果」の両方を書き換える）

## 変更を検証する手順

1. 変更が上の対応表のコードに当たるか確かめる。当たらなければ、この検証は不要
2. 当たるなら、変更をモデルに写す。1 回の DB 書き込みか 1 回のチャネル操作を、1 アクションにする。ctx に縛られた書き込みは「`expired` なら失敗」、`WithoutCancel` の書き込みは「常に成功」として書く。アクションの直前のコメントに、対応するコードを書く
3. `check.sh` を実行する
4. 結果を読む
   - baseline どおり: 変更は保証された性質を壊していない（モデルの範囲内で）
   - `PASS` が `FAIL` に変わった: `.verify-artifacts/formal/<日時>/<設定>.out` の反例を `/statechart` で読み、ステップをコードの行に当て直す。どのステップもコードで実際に起きうるなら、本物のバグとして報告する。コードでは起きえないステップがあるなら、モデルの写し間違いなので、モデルを直す。性質を弱めて通してはいけない
   - `FAIL` が `PASS` に変わった（F1 を直した等）: その修正がモデルに正しく写っているか確かめてから、`spec/baseline.txt` と「現在の結果」を更新する
   - `ERROR`: モデルの構文・意味のエラー。`.out` に SANY のエラー位置が出る
5. 意図した仕様変更で性質そのものが変わるなら、性質を書き換え、その理由を「何を保証するか」の表に書く

## 範囲と前提（ここに書いていないことは保証しない）

- 規模: ジョブ 3 件、ワーカー 2 本、キューのバッファ 1 で全状態を探索する。性質はジョブやワーカーの対称性に依存しないが、それより大きな構成を証明したわけではない
- サーバが動いている間だけを見る。再起動時の `MarkStaleJobsError`、シャットダウン時の `queue.Close()` と `Run` の終了は、モデルにない
- ctx が切れていないときの SQLite への書き込み（`UpdateStatus` など）は、`SaveAnalysis` と `SetAnalysisID` 以外は成功すると仮定する。`fail()` の 5 秒の cleanup 書き込みも成功すると仮定する
- `process` の `j == nil`（ジョブ行がない）分岐は、`Execute` が保存してから enqueue するので起きないとして、モデル化していない
- 解析の中身（グラフ・クラスタ・diff が正しいか）は対象外。ジョブの状態遷移だけを見る

## 検証したことの記録

- 2026-12-13: スキル作成時に壊れたコードで検出できるかを試した
  - 一時的な変更: `worker.go` で `UpdateStatus(done)` を `UpdateAnalysisID` の前に移した。モデルにも写し、`SaveAnalysis → MarkDone → SetAnalysisID` の順にした
  - 結果: `check.sh` が `Safety: FAIL DoneHasAnalysis` を出した。反例は「`SaveAnalysis` → `MarkDone`（done を書く）→ まだ `analysis_id` がない状態」で、この瞬間にポーリングすると `/api/graph` は 409 を返す
  - 同じ変更で `Progress` は PASS になった。`done` が先に書かれるので、F1 の窓がなくなるため
  - 後始末: 一時的な変更はすべて元に戻し、`check.sh` が baseline どおり（exit 0）に戻ることを確かめた
  - 途中で、モデルの編集ミス（`>>` の欠落）が `ERROR` として報告された。構文エラーは性質の違反と区別して出る
- F1 を直したモデル（`MarkDone` が常に成功する）で `Progress` が PASS になるかは、まだ試していない。F1 を直すときに確かめる
