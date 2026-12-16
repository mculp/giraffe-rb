# frozen_string_literal: true

# This template's bytes form part of the approved script SHA.
PrGraph::Seed::RemoteScript::TEMPLATE = <<'SEED_RUBY'
        # frozen_string_literal: true
        # Approved seed plan (the executable copy is encoded below):
        # __GIRAFFE_SEED_COMMENT__
        require "base64"
        require "digest"
        require "json"
        require "time"

        plan = JSON.parse(Base64.strict_decode64("__GIRAFFE_SEED_BASE64__"))

        class PrGraphSeedFailure < StandardError; end

        class PrGraphSeed
          attr_reader :results

          def initialize(plan)
            @plan = plan
            @run_id = plan.fetch("run_id")
            @results = plan.fetch("scenarios").map do |scenario|
              {
                "id" => scenario.fetch("id"),
                "description" => scenario.fetch("description"),
                "idempotency_key" => stable_key_for(scenario.fetch("id"), "scenario"),
                "status" => scenario["ruby"] ? "pending" : "skipped",
                "mutations" => []
              }
            end
            @cleanup_actions = []
            @restorers = []
            @current = nil
          end

          def stable_key(label)
            text = label.to_s
            unless text.match?(/\A[A-Za-z0-9][A-Za-z0-9._:-]{0,127}\z/)
              raise PrGraphSeedFailure, "invalid stable-key label"
            end
            stable_key_for(@current.fetch("id"), text)
          end

          def ensure_record(label:, find:, create:, cleanup: nil)
            key = stable_key(label)
            record = find.call(key)
            created = record.nil?
            record = create.call(key) if created
            unless record && (!record.respond_to?(:persisted?) || record.persisted?)
              details = record.respond_to?(:errors) ? record.errors.full_messages.join(", ") : "no persisted record returned"
              raise PrGraphSeedFailure, "record creation failed: " + details
            end
            identity = record_identity(record)
            instruction = cleanup || "delete " + identity + " when its seed key is " + key
            mutation(
              kind: "record", identity: identity, action: created ? "created" : "reused",
              created: created, changed: created, previous: nil,
              current: {"seed_key" => key},
              cleanup: instruction, transactional: true
            )
            record
          end

          def update(label:, record:, attributes:)
            raise PrGraphSeedFailure, "update attributes must be a non-empty hash" unless attributes.is_a?(Hash) && !attributes.empty?
            stable_key(label)
            previous = attributes.keys.to_h { |key| [key.to_s, record.public_send(key)] }
            changed = attributes.any? { |key, value| record.public_send(key) != value }
            if changed
              record.assign_attributes(attributes)
              saved = record.save
              unless saved
                details = record.respond_to?(:errors) ? record.errors.full_messages.join(", ") : "save returned false"
                raise PrGraphSeedFailure, "record update failed: " + details
              end
            end
            identity = record_identity(record)
            mutation(
              kind: "record", identity: identity, action: changed ? "updated" : "unchanged",
              created: false, changed: changed, previous: previous,
              current: attributes.keys.to_h { |key| [key.to_s, record.public_send(key)] },
              cleanup: "restore " + identity + " attributes to " + JSON.generate(json_value(previous)),
              transactional: true
            )
            record
          end

          def enable_flag(label:, name:, actor: nil)
            stable_key(label)
            flag = name.to_sym
            previous = actor ? Flipper.enabled?(flag, actor) : Flipper.enabled?(flag)
            identity = "flipper:" + name.to_s + ":" + actor_identity(actor)
            instruction = previous ? "leave " + identity + " enabled" : "disable " + identity
            action = cleanup_action("flag", identity, instruction, previous ? "not_needed" : "pending")
            unless previous
              @restorers << [action, lambda do
                actor ? Flipper.disable(flag, actor) : Flipper.disable(flag)
                restored = actor ? Flipper.enabled?(flag, actor) == previous : Flipper.enabled?(flag) == previous
                raise PrGraphSeedFailure, "feature flag restore did not recover its prior state" unless restored
                true
              end]
              actor ? Flipper.enable(flag, actor) : Flipper.enable(flag)
            end
            current = actor ? Flipper.enabled?(flag, actor) : Flipper.enabled?(flag)
            raise PrGraphSeedFailure, "feature flag did not become enabled" unless current
            mutation(
              kind: "flag", identity: identity, action: previous ? "already_enabled" : "enabled",
              created: false, changed: !previous, previous: previous, current: current,
              cleanup: instruction, transactional: false, registered_action: action
            )
            current
          end

          def nontransactional(label:, kind:, identity:, previous:, cleanup:, apply:, restore:)
            stable_key(label)
            unless apply.respond_to?(:call) && restore.respond_to?(:call)
              raise PrGraphSeedFailure, "nontransactional apply and restore must be callable"
            end
            action = cleanup_action(kind.to_s, identity.to_s, cleanup.to_s, "pending")
            @restorers << [action, restore]
            entry = mutation(
              kind: kind.to_s, identity: identity.to_s, action: "external",
              created: false, changed: true, previous: previous, current: nil,
              cleanup: cleanup.to_s, transactional: false, registered_action: action
            )
            applied = apply.call
            raise PrGraphSeedFailure, "nontransactional apply returned false" if applied == false
            entry["current"] = json_value(applied)
            entry["current"]
          end

          def run
            error = nil
            begin
              ActiveRecord::Base.transaction do
                @plan.fetch("scenarios").each_with_index do |scenario, index|
                  next unless scenario["ruby"]
                  @current = @results.fetch(index)
                  seed = self
                  eval(scenario.fetch("ruby"), binding, "seed-scenario:" + scenario.fetch("id"), 1)
                  @current["status"] = "succeeded"
                end
              end
            rescue StandardError => exception
              error = {"class" => exception.class.name, "message" => exception.message.to_s.lines.first.to_s.chomp}
              @current["status"] = "failed" if @current
              @results.each do |result|
                result["status"] = "rolled_back" if result["status"] == "succeeded"
                result["status"] = "skipped" if result["status"] == "pending"
              end
              rollback_transactional_actions
              restore_nontransactional
            ensure
              @current = nil
            end

            status = error ? "failed" : "succeeded"
            cleanup = cleanup_report(status)
            {
              "schema_version" => 1,
              "run_id" => @plan.fetch("run_id"),
              "candidate_sha" => @plan.fetch("candidate_sha"),
              "target" => @plan.fetch("target"),
              "status" => status,
              "observed_at" => Time.now.utc.iso8601(6),
              "scenarios" => @results,
              "cleanup" => cleanup,
              "error" => error
            }
          end

          private

          def stable_key_for(scenario_id, label)
            "prg-" + Digest::SHA256.hexdigest([@run_id.downcase, scenario_id, label].join("\0"))[0, 28]
          end

          def mutation(kind:, identity:, action:, created:, changed:, previous:, current:, cleanup:, transactional:, registered_action: nil)
            entry = {
              "kind" => kind.to_s,
              "identity" => identity.to_s,
              "action" => action,
              "created" => created,
              "changed" => changed,
              "previous" => json_value(previous),
              "current" => json_value(current),
              "cleanup" => cleanup.to_s
            }
            @current.fetch("mutations") << entry
            if registered_action.nil?
              registered_action = cleanup_action(kind.to_s, identity.to_s, cleanup.to_s, changed ? "pending" : "not_needed")
            end
            registered_action["transactional"] = transactional
            entry
          end

          def cleanup_action(kind, identity, instruction, status)
            action = {"kind" => kind, "identity" => identity, "instruction" => instruction, "status" => status}
            @cleanup_actions << action
            action
          end

          def rollback_transactional_actions
            @cleanup_actions.each do |action|
              action["status"] = "rolled_back" if action.delete("transactional") && action["status"] == "pending"
            end
          end

          def restore_nontransactional
            @restorers.reverse_each do |action, restore|
              begin
                restored = restore.call
                raise PrGraphSeedFailure, "restore returned false" if restored == false
                action["status"] = "restored"
              rescue StandardError => exception
                action["status"] = "failed"
                action["restore_error"] = exception.class.name + ": " + exception.message.to_s.lines.first.to_s.chomp
              end
            end
          end

          def cleanup_report(status)
            @cleanup_actions.each { |action| action.delete("transactional") }
            residuals = @cleanup_actions.each_with_object([]) do |action, values|
              next unless action["status"] == "failed"
              values << action.fetch("identity") + " restore failed: " + action.delete("restore_error").to_s
            end
            required = status == "succeeded" && @cleanup_actions.any? { |action| action["status"] == "pending" }
            cleanup_status = if residuals.any?
                               "incomplete"
                             elsif status == "failed" && @cleanup_actions.any?
                               "restored"
                             elsif required
                               "available"
                             else
                               "not_required"
                             end
            {"required" => required, "status" => cleanup_status, "actions" => @cleanup_actions, "residuals" => residuals}
          end

          def record_identity(record)
            name = record.class.respond_to?(:name) ? record.class.name : record.class.to_s
            identifier = record.respond_to?(:id) ? record.id : record.object_id
            name.to_s + ":" + identifier.to_s
          end

          def actor_identity(actor)
            return "global" unless actor
            return actor.flipper_id.to_s if actor.respond_to?(:flipper_id)
            record_identity(actor)
          end

          def json_value(value)
            JSON.parse(JSON.generate(value))
          rescue JSON::GeneratorError, TypeError
            value.to_s
          end
        end

        runtime = PrGraphSeed.new(plan)
        result = runtime.run
        puts "PR_GRAPH_SEED_MANIFEST=" + JSON.generate(result)
        exit(result.fetch("status") == "succeeded" ? 0 : 1)
SEED_RUBY
