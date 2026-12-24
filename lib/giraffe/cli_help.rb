# frozen_string_literal: true

module Giraffe
  module CliHelp
    USAGE = <<~TEXT.freeze
      Usage: giraffe start TICKET [--config FILE] [--workflow ID] [--ticket-file FILE] [--dry-run | --background]
             giraffe project_preview PROJECT_ID [--config FILE] [--project-file FILE]
             giraffe project_start PROJECT_ID [--config FILE] [--project-file FILE] [--workflow ID] [--background]
             giraffe project_tick RUN.jsonl
             giraffe project_run RUN.jsonl [--interval SECONDS]
             giraffe resume RUN.jsonl [--background] [--keep-edits | --discard-edits] [--extra-turns N] [--max-model-calls N] [--max-run-seconds N]
             giraffe promote RUN.jsonl [--background]
             giraffe status|graph|events|preview_proof|harness|sync|cancel RUN.jsonl|RUN_ID [--config FILE]
             giraffe answer RUN.jsonl QUESTION_ID ANSWER [--summary]
             giraffe answer RUN.jsonl --answer QUESTION_ID=ANSWER [--answer ...] [--summary]
             giraffe answer RUN.jsonl --batch FILE|-|JSON [--summary]
             giraffe approve RUN.jsonl APPROVAL_ID
             giraffe request_changes RUN.jsonl APPROVAL_ID [NOTE]
             giraffe catalog_nodes RUN.jsonl
             giraffe propose_edit|confirm_edit RUN.jsonl [NODE_TYPE [BEFORE] | text "Add a Human Approval gate before Publish"]
             giraffe observe [RUN_ID] --runs-dir DIR [--after SEQ]
             giraffe artifact RUN_ID ARTIFACT_ID --runs-dir DIR
             giraffe control [--config FILE | --dir DIR] < request.json
             giraffe init [--dir PATH] [--output PATH] [--write] [--force] [--json]
             giraffe doctor [--config FILE] [--json]
             giraffe runs [--config FILE] [--runs-dir DIR] [--limit N] [--json]
             giraffe restore RUN_ID --context REF --ticket ID --destination DIR
             giraffe restore RUN_ID --database PATH --ticket ID --destination DIR
      Without --config, start, project_start, control, doctor and run IDs use the nearest .giraffe/config.yml in this Git checkout.
      giraffe runs lists the newest local runs first; --limit N defaults to 20.
      Use --request-id ID on start, resume, promote, harness, answer, approve, cancel or sync for safe retries.
      Use --actor NAME to record who approved, requested changes, promoted or confirmed an edit (default: local).
      A BUILD batch paused with edits keeps them on resume (--keep-edits, the default); --discard-edits removes them.
      --extra-turns N adds N turns to a unit that stopped on max_turns; pinned turns plus N may not exceed 200.
      --max-model-calls N raises the run's model-call ceiling on resume; N must be 1..500 and never lowers an existing limit.
      --max-run-seconds N raises the run's wall-clock ceiling on resume; N must be 1..86400 and never lowers an existing limit.
      Use --batch (JSON file, - for stdin, or inline JSON) or repeated --answer ID=TEXT to answer multiple questions at once.
      Use --summary on answer for a concise response without the full graph snapshot.
      Use --expected-revision N on changes to an existing run to reject stale commands.
    TEXT
  end
end
