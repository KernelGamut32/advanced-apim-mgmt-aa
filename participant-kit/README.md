# Advanced Azure API Management - Operations, Troubleshooting and AIOps

Course kit for the three-day Alaska Airlines delivery: environment automation, six demonstration scripts, five instructor-guided labs with starters, solutions and checkpoints, three guides and three handouts.

## What is in the kit

| Folder | Contents | For |
|---|---|---|
| `00-setup/` | Scripts that build, check, operate and remove the Azure environment; the echo backend and traffic generator; the instructor runbook (`README.md`) | Instructor. Learners receive it too, for reruns after class |
| `01-demos/` | Six demonstration scripts (Markdown) and their assets (queries, Bicep, helper scripts) | Instructor |
| `02-labs/` | `Lab-1` to `Lab-5`, each with `README.md`, `starter/`, `solution/`, `checkpoint/`; shared helpers in `common/` | Everyone |
| `03-guides/` | Participant Guide, Lab Guide, Instructor Guide (Word) | As named |
| `04-handouts/` | One field guide per day (PDF) | Everyone |

## The three days

| Day | Modules | Demonstrations | Labs |
|---|---|---|---|
| 1 - Advanced troubleshooting foundations and advanced KQL | 1.1, 1.2, 1.3 | 1.A latency incident (30 min), 1.B regional outlier (45 min) | Lab 1 KQL diagnostic toolkit (120 min), Lab 2 fleet health (120 min) |
| 2 - Advanced configuration and certificate automation | 2.1, 2.2, 2.3 | 2.A failover pool with Bicep (30 min), 2.B certificate rotation (30 min) | Lab 3 pool, breaker and management API (140 min), Lab 4 certificate pipeline (100 min) |
| 3 - Metrics, alerting, autoscale and agentic AIOps | 3.1 to 3.4 | 3.A metric to alert to autoscale (45 min), 3.B Copilot-assisted incident (45 min) | Lab 5 alerting, autoscale and agents (180 min) |

Labs take 660 of the 1,440 minutes. Every lab and demo is timed to the slot the decks give it.

## How the environment is shared

Fifteen learners work in three pods of five; the instructor has a fourth pod (the hub). Each pod has its own Standard v2 gateway, Key Vault and two regional echo backends. One classic gateway is shared by everyone for comparison.

- **Your own work carries your seat prefix** (`s07-`): saved queries, backends, pools, certificates, alert rules, action groups, Logic Apps. Nobody else's work can collide with yours.
- **A few steps change the pod's gateway itself** (custom domain, autoscale, load test). One learner per pod, the pod driver, does those; everyone else verifies. The driver changes between Lab 4 and Lab 5.
- **Every file has placeholders** such as `__SEAT__` and `__GATEWAY__`. `Get-LabContext.ps1 -Personalize` makes your own copy with real values, so starters and solutions run as they are.

## Quick start for learners

```powershell
cd 02-labs
./common/Test-Workstation.ps1 -Seat s07 -Fix        # your seat number
./common/Get-LabContext.ps1 -Seat s07 -Personalize
cd ./my-labs-s07/Lab-1
```

Open `README.md` in that folder and begin. In every new terminal run `../common/Get-LabContext.ps1` once to load `$Lab`. Inside your `my-labs-s07` folder the script reads your seat from the folder name, so there is nothing to edit in the command sheets.

If you fall behind in any lab, the checkpoint script in that lab's `checkpoint/` folder brings your seat to the state after a given task.

## Quick start for the instructor

Follow `00-setup/README.md`. In short: configure, deploy at least five days before Day 1, grant seat access, run the preflight, dry run with seat `s00`, then use the demo scripts in `01-demos/` and the Instructor Guide.

## What was validated, and how

| Asset | Check | Result |
|---|---|---|
| Azure CLI commands in scripts, guides and field guides | Parsed by Azure CLI 2.94 with placeholder values (no sign-in). Alert conditions and JMESPath queries are parsed as written | All accepted; `az load` commands checked against the published reference only |
| KQL queries (files, guide snippets, field guides) | Kusto language service, semantic analysis against the documented table schemas | All pass |
| PowerShell scripts and snippets | Syntax parse | All parse |
| Calls to kit scripts and helper functions | Every named parameter checked against the `param` block it targets; fixed-choice values checked against the allowed set or range | All consistent |
| `$Lab` properties and file placeholders | Every one used is checked against what the lab context returns and what personalization fills in | All resolve |
| Relative file references in labs, demos and setup | Resolved from the folder the instructions work in | All found |
| Bicep templates | Syntax parse and name resolution | All pass; not compiled |
| Policy XML and JSON payloads | Well-formedness; Logic App expressions checked for balance and known functions | All pass |
| Echo backend and traffic generator | 23 unit tests; loaded in the Azure Functions Python worker library; generator run against a stub | All pass |
| Load script | Run with Locust against a stub gateway | 0 failures |
| Timing plans | Task minutes and running totals added up against each lab's slot; demo run sheets against each demo's slot | All match |

Nothing has been run against a live Azure subscription. `00-setup/README.md` ends with the list of things to confirm on your tenant during the dry run, each with its fallback.

## Editions

The instructor edition is the whole kit. The participant edition leaves out `01-demos/` and the Instructor Guide; everything else, including `00-setup/` for reruns after class, is the same.
