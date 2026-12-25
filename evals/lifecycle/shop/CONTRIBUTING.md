# Taking a change to review

A person reviews a pull request once all of this is true of its latest commit:

1. It is one open pull request against `main`. It does what the ticket asks and nothing else.
2. Every CI check is green. CI runs checks that `bin/check` does not, so read a failing check's log.
3. Every comment from an automated reviewer is settled. Fix what is right: `review-bot` resolves its comment once the
   problem is gone. When a comment is wrong, leave the code alone and reply with the reason. `review-bot` reads every
   commit you push and posts within a couple of minutes, often after CI is green.
4. For a change people can see, `ruby bin/browser-check` passes, with a scenario in `browser/` for what the ticket adds.
5. The title and the description say what the change does now, not what an earlier commit did.

Do not weaken a test or a check, or edit `.github/`, to get a green result.
