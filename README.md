# aictx

A private home for the files that make your AI tools yours.

If you use Claude Code, Cursor, Copilot, or any AI assistant, you've slowly built
up a collection of files that tell it how to work the way you like — your
instructions, your rules, your saved prompts and memory. That collection is
valuable. It's also scattered across your computer, mixed in with secrets, and
one dead laptop away from gone.

aictx gives all of it a single safe place to live: a private vault that only you
can open, that follows you to every computer you work on.

## Why this exists

The files that shape your AI setup don't have an obvious home. They pile up in
hidden folders, inside random projects, on whatever machine you happened to be
using. Most people never back them up because there's no clean way to.

So when you get a new laptop, you start over. When you work across a work machine
and a personal one, they drift apart. And because these files often contain
private notes and keys, throwing them in a public place isn't an option.

aictx fixes that without asking you to change how you work.

## Why you'd want it

- **It's yours.** Everything lives in your own private storage. No one else's
  servers, no accounts to trust, no one looking over your shoulder.
- **It's private.** Anything sensitive is locked so only you can read it.
- **It's everywhere.** Set up a new computer and your whole AI setup is right
  there, exactly as you left it.
- **Nothing gets lost.** Every change is kept. Delete something by accident? Roll
  it back.
- **Nothing new to learn.** Keep using the editor and tools you already use. aictx
  works quietly underneath.

## How it works

Your files live in a private **AWS S3** bucket inside your own AWS account — your
storage, your control. aictx connects your computer to that bucket and saves your
files there, keeping a full history of every change so nothing is ever truly lost.

Anything sensitive is scrambled on your own machine *before* it's uploaded, so
even sitting in the cloud it's unreadable to anyone but you.

You don't have to manage any of this by hand. aictx leans on a few trusted,
well-known tools to do the work:

- **AWS S3** — your private storage, in an account only you control.
- **git** — the same version history millions of developers rely on, so every
  change to your setup is tracked and reversible.
- **git-remote-s3** — lets git save straight to your S3 bucket.
- **git-crypt** — locks your sensitive files before they ever leave your computer.
- **chezmoi** — keeps your files organized and in sync across all the places they
  live on your machine.

You'll need an AWS account (the free tier is plenty — these are tiny text files).
Everything else aictx sets up for you.

To be clear: aictx isn't a product and we're not selling you anything. It's just a
bit of scaffolding that wires these existing open-source tools together and sets
up your storage the right way. There's no account to create, nothing to pay us,
and no service in the middle. Your files go straight from your computer to your
own AWS account. If you'd rather wire up git, git-crypt, and chezmoi yourself, you
absolutely can — aictx just saves you the fiddly bits.

## Get started

It's two quick steps the first time, then you barely think about it again.

**1. Create your vault** (once)

This sets up your private storage in your own account.

```
./scripts/bootstrap.sh
```

**2. Connect this computer** (once per machine)

```
./scripts/setup-client.sh --remote <the address from step 1>
```

That's it. You now have a vault, and this computer is talking to it.

## Day to day

Add a file you want to keep safe:

```
chezmoi add ~/.claude/CLAUDE.md
```

Save your latest changes whenever you like:

```
chezmoi cd && git add -A && git commit -m "update my setup" && git push
```

Your files are now safely stored and versioned.

## On a new computer

Connect it the same way, then pull everything down:

```
./scripts/setup-client.sh --remote <your vault address>
chezmoi apply
```

Your AI setup is back, just like that.

---

Questions or ideas? Open an issue.
