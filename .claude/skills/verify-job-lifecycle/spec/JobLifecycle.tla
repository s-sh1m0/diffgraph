---------------------------- MODULE JobLifecycle ----------------------------
(***************************************************************************)
(* 解析ジョブのライフサイクル（投入 → キュー → ワーカー → done / error）のモデル。 *)
(* 各アクションが対応するコードは、アクションの直前のコメントに書いてある。          *)
(* 1 アクション = コード上の 1 回の DB 書き込みか、1 回のチャネル操作。              *)
(*                                                                         *)
(* 範囲: サーバが動いている間。再起動（MarkStaleJobsError）とシャットダウンは       *)
(* モデル化していない。ctx の期限切れはジョブ単位のタイムアウトとして扱う。         *)
(***************************************************************************)
EXTENDS Naturals, Sequences

CONSTANTS
    Jobs,       \* 投入されうるジョブ（別々の HTTP リクエスト）
    Workers,    \* 解析ワーカー（main.go の workerCount 本の goroutine）
    QueueCap,   \* job.Queue のバッファ長（main.go の JOB_QUEUE_BUFFER）
    NoJob

VARIABLES
    status,      \* jobs.status 列。"none" は行がまだない
    hasAnalysis, \* jobs.analysis_id 列が設定済みか
    handler,     \* AnalyzePRUseCase.Execute の進行: "idle" | "saved" | "returned"
    queue,       \* job.Queue のチャネルに入っている Item の列
    pc,          \* Worker.process の進行
    cur,         \* ワーカーが処理中のジョブ
    expired      \* process の ctx（context.WithTimeout）が期限切れか

vars == <<status, hasAnalysis, handler, queue, pc, cur, expired>>

Statuses == {"none", "pending", "running", "done", "error"}
PCs == {"idle", "markRunning", "pipeline", "saveAnalysis", "setAnalysisID", "markDone", "fail"}

TypeOK ==
    /\ status \in [Jobs -> Statuses]
    /\ hasAnalysis \in [Jobs -> BOOLEAN]
    /\ handler \in [Jobs -> {"idle", "saved", "returned"}]
    /\ queue \in Seq(Jobs)
    /\ Len(queue) <= QueueCap
    /\ pc \in [Workers -> PCs]
    /\ cur \in [Workers -> Jobs \cup {NoJob}]
    /\ expired \in [Workers -> BOOLEAN]

Init ==
    /\ status = [j \in Jobs |-> "none"]
    /\ hasAnalysis = [j \in Jobs |-> FALSE]
    /\ handler = [j \in Jobs |-> "idle"]
    /\ queue = <<>>
    /\ pc = [w \in Workers |-> "idle"]
    /\ cur = [w \in Workers |-> NoJob]
    /\ expired = [w \in Workers |-> FALSE]

Goto(w, next) == pc' = [pc EXCEPT ![w] = next]

-----------------------------------------------------------------------------
(* usecase/analyze_pr.go: Execute *)

\* キャッシュヒット: analysis_id 付きの done ジョブを uc.jobs.Save して返す。enqueue しない
SubmitCached(j) ==
    /\ handler[j] = "idle"
    /\ status' = [status EXCEPT ![j] = "done"]
    /\ hasAnalysis' = [hasAnalysis EXCEPT ![j] = TRUE]
    /\ handler' = [handler EXCEPT ![j] = "returned"]
    /\ UNCHANGED <<queue, pc, cur, expired>>

\* キャッシュなし: pending のジョブを uc.jobs.Save する
SubmitSave(j) ==
    /\ handler[j] = "idle"
    /\ status' = [status EXCEPT ![j] = "pending"]
    /\ handler' = [handler EXCEPT ![j] = "saved"]
    /\ UNCHANGED <<hasAnalysis, queue, pc, cur, expired>>

\* uc.queue.Enqueue（infra/job/queue.go: Enqueue）。満杯ならブロックする
Enqueue(j) ==
    /\ handler[j] = "saved"
    /\ Len(queue) < QueueCap
    /\ queue' = Append(queue, j)
    /\ handler' = [handler EXCEPT ![j] = "returned"]
    /\ UNCHANGED <<status, hasAnalysis, pc, cur, expired>>

-----------------------------------------------------------------------------
(* infra/job/worker.go: Run / process *)

\* Run: case item := <-w.queue.Recv()。process が新しい ctx（WithTimeout）を作る
Recv(w) ==
    /\ pc[w] = "idle"
    /\ queue /= <<>>
    /\ cur' = [cur EXCEPT ![w] = Head(queue)]
    /\ queue' = Tail(queue)
    /\ expired' = [expired EXCEPT ![w] = FALSE]
    /\ Goto(w, "markRunning")
    /\ UNCHANGED <<status, hasAnalysis, handler>>

\* UpdateStatus(ctx, running)。ctx が切れていれば書き込みは失敗し、ログだけ残して続行する
MarkRunning(w) ==
    /\ pc[w] = "markRunning"
    /\ status' = IF expired[w] THEN status ELSE [status EXCEPT ![cur[w]] = "running"]
    /\ Goto(w, "pipeline")
    /\ UNCHANGED <<hasAnalysis, handler, queue, cur, expired>>

\* FindByID 〜 ListChangedGoFiles 〜 buildBothGraphs 〜 Cluster が成功する
PipelineOK(w) ==
    /\ pc[w] = "pipeline"
    /\ ~expired[w]
    /\ Goto(w, "saveAnalysis")
    /\ UNCHANGED <<status, hasAnalysis, handler, queue, cur, expired>>

\* 同じ区間が失敗する（ctx 切れ、Go でない PR、clone 失敗など）→ fail(...)
PipelineFail(w) ==
    /\ pc[w] = "pipeline"
    /\ Goto(w, "fail")
    /\ UNCHANGED <<status, hasAnalysis, handler, queue, cur, expired>>

\* w.analyses.Save(ctx, a)。成功すれば次へ、失敗（ctx 切れ・DB エラー）なら fail
SaveAnalysis(w) ==
    /\ pc[w] = "saveAnalysis"
    /\ IF expired[w] THEN Goto(w, "fail")
       ELSE Goto(w, "setAnalysisID") \/ Goto(w, "fail")
    /\ UNCHANGED <<status, hasAnalysis, handler, queue, cur, expired>>

\* w.jobs.UpdateAnalysisID(ctx, ...)。失敗なら fail
SetAnalysisID(w) ==
    /\ pc[w] = "setAnalysisID"
    /\ IF expired[w]
         THEN Goto(w, "fail") /\ UNCHANGED hasAnalysis
         ELSE \/ Goto(w, "markDone") /\ hasAnalysis' = [hasAnalysis EXCEPT ![cur[w]] = TRUE]
              \/ Goto(w, "fail") /\ UNCHANGED hasAnalysis
    /\ UNCHANGED <<status, handler, queue, cur, expired>>

\* UpdateStatus(ctx, done)。ctx が切れていれば失敗し、ログだけ残して process を抜ける
MarkDone(w) ==
    /\ pc[w] = "markDone"
    /\ status' = IF expired[w] THEN status ELSE [status EXCEPT ![cur[w]] = "done"]
    /\ Goto(w, "idle")
    /\ cur' = [cur EXCEPT ![w] = NoJob]
    /\ UNCHANGED <<hasAnalysis, handler, queue, expired>>

\* fail(): context.WithoutCancel + 5 秒の cleanupCtx で UpdateStatus(error)。ctx 切れの影響を受けない
Fail(w) ==
    /\ pc[w] = "fail"
    /\ status' = [status EXCEPT ![cur[w]] = "error"]
    /\ Goto(w, "idle")
    /\ cur' = [cur EXCEPT ![w] = NoJob]
    /\ UNCHANGED <<hasAnalysis, handler, queue, expired>>

\* process 中のどの時点でも、ジョブ単位のタイムアウト（jobTimeout）は切れうる
Expire(w) ==
    /\ pc[w] /= "idle"
    /\ ~expired[w]
    /\ expired' = [expired EXCEPT ![w] = TRUE]
    /\ UNCHANGED <<status, hasAnalysis, handler, queue, pc, cur>>

WorkerStep(w) ==
    \/ Recv(w) \/ MarkRunning(w) \/ PipelineOK(w) \/ PipelineFail(w)
    \/ SaveAnalysis(w) \/ SetAnalysisID(w) \/ MarkDone(w) \/ Fail(w)

Next ==
    \/ \E j \in Jobs : SubmitCached(j) \/ SubmitSave(j) \/ Enqueue(j)
    \/ \E w \in Workers : WorkerStep(w) \/ Expire(w)

\* ユーザーの投入とタイムアウトには公平性を課さない（起きなくてもよい）。
\* 投入済みリクエストの Enqueue と、ワーカーの各ステップは、いつかは進む。
Spec ==
    /\ Init
    /\ [][Next]_vars
    /\ \A j \in Jobs : SF_vars(Enqueue(j))
    /\ \A w \in Workers : WF_vars(WorkerStep(w))

-----------------------------------------------------------------------------
(* 性質 *)

\* done のジョブには analysis_id がある。ないと GET /api/graph が 409 を返し、フロントは
\* ポーリングを止めたままグラフ画面でエラーになる（usecase/get_analysis.go: GetGraph）
DoneHasAnalysis == \A j \in Jobs : status[j] = "done" => hasAnalysis[j]

\* done / error になったジョブは、別の状態に戻らない
TerminalStays ==
    [][\A j \in Jobs : status[j] \in {"done", "error"} => status'[j] = status[j]]_vars

\* 動いている処理が何もない（全ワーカーが待機、キューが空、Enqueue 待ちのリクエストもない）とき、
\* pending / running のジョブは残っていない。残っていると、フロントの useJobStatus が
\* 1.5 秒ごとのポーリングを止めずに「解析中…」を出し続ける
Quiescent ==
    ( /\ queue = <<>>
      /\ \A w \in Workers : pc[w] = "idle"
      /\ \A j \in Jobs : handler[j] /= "saved" )
    => \A j \in Jobs : status[j] \notin {"pending", "running"}

\* 投入されたジョブは、いつか done か error になる
Settles == \A j \in Jobs : (status[j] \in {"pending", "running"}) ~> (status[j] \in {"done", "error"})

=============================================================================
