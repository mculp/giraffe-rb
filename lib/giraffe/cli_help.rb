# frozen_string_literal: true

module Giraffe
  module CliHelp
    USAGE = <<~TEXT.freeze
      Usage: giraffe start TICKET --config FILE [--workflow ID] [--ticket-file FILE] [--dry-run | --background]
             giraffe resume RUN.jsonl [--background]
             giraffe status|graph|events|harness|sync|cancel RUN.jsonl
             giraffe answer RUN.jsonl QUESTION_ID ANSWER
             giraffe approve RUN.jsonl APPROVAL_ID
             giraffe observe [RUN_ID] --runs-dir DIR [--after SEQ]
             giraffe artifact RUN_ID ARTIFACT_ID --runs-dir DIR
             giraffe control --config FILE < request.json
             giraffe restore RUN_ID --context REF --ticket ID --destination DIR
             giraffe restore RUN_ID --database PATH --ticket ID --destination DIR
      Use --request-id ID on start, resume, harness, answer, approve, cancel or sync for safe retries.
      Use --expected-revision N on changes to an existing run to reject stale commands.
    TEXT
  end
end
