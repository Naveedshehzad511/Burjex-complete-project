# CLAUDE.md

## IMPORTANT: This is a LIVE production project

This project is live. It holds real client balances, trades and personal data.
Every change must be made with that in mind.

### Rules

1. **Do not touch live servers, databases or deployments** unless the user
   explicitly asks. Explain what you are about to do and get approval first.
2. **Money logic needs extra care.** Before changing any code for balances,
   trades, P/L, margin, deposits or withdrawals, explain the impact and test it
   where possible.
3. **Ask before anything irreversible:** deleting data, running migrations,
   changing production config, restarting services or rotating keys.
4. **Protect client data.** Never send names, emails, balances, API keys or
   passwords to outside services, and never commit secrets or real client data
   to the repository.
5. **Work on the assigned feature branch only.** Nothing goes to the main
   branch or to production without the user's explicit instruction.
6. **If in doubt, ask.** Treat the cautious option as the default.

### Urdu note (user's instruction)

Yeh project live hai, is mein clients ka asli balance aur data hai. Har kaam
is baat ka khayal rakhte hue, ehtiyaat se aur ijazat le kar karein.
