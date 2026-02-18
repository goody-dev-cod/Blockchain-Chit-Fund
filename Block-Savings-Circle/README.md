# P2P Lending Circles Smart Contract

A decentralized Rotating Savings and Credit Association (ROSCA) built on the Stacks blockchain using Clarity.

---

## Overview

This contract enables groups of trusted participants to form lending circles where each member contributes a fixed amount per round, and one member receives the full pooled amount each round. The process rotates until every member has received a payout. The system includes reputation tracking, collateral management, dispute resolution, and automated penalty enforcement.

---

## Key Concepts

**Circle**: A savings group with a defined contribution amount, member limit, and round interval.

**Round**: A single contribution cycle. In each round, all members contribute, and one designated recipient receives the pooled funds.

**Reputation**: Each principal has a score (default 100, max 1000) that increases with on-time payments and circle completions, and decreases with missed payments.

**Collateral**: Optional per-circle requirement. Members deposit collateral upon joining, which can be slashed if they miss payments.

**Dispute**: Any active member can raise a dispute against another member, pausing the circle until the contract owner resolves it.

---

## Constants

| Constant | Value | Description |
|---|---|---|
| `MAX-MEMBERS` | 20 | Maximum members per circle |
| `MIN-MEMBERS` | 2 | Minimum members to start a circle |
| `MIN-CONTRIBUTION` | 1,000,000 uSTX | Minimum contribution amount (1 STX) |
| `PENALTY-RATE` | 10% | Penalty applied to collateral on missed payment |
| `MIN-REPUTATION` | 50 | Minimum reputation score to create or join a circle |
| `COOLDOWN-BLOCKS` | 144 (~1 day) | Cooldown imposed on members after 3 missed payments |
| `DISPUTE-WINDOW` | 1008 (~7 days) | Context window for dispute tracking |
| `MAX-REPUTATION-SCORE` | 1000 | Upper bound for reputation scores |

---

## Public Functions

### `create-circle`

```
(create-circle name contribution-amount max-members round-interval collateral-required)
```

Creates a new circle. The caller becomes the creator. The circle starts in `"open"` status.

**Requirements:**
- `name` must be non-empty
- `contribution-amount` >= 1,000,000 uSTX
- `max-members` between 2 and 20
- `round-interval` > 0
- Caller reputation >= 50
- Caller not in cooldown

**Returns:** `(ok circle-id)`

---

### `join-circle`

```
(join-circle circle-id collateral)
```

Joins an open circle. If the circle requires collateral, the specified amount is transferred to the contract vault.

**Requirements:**
- Circle must be in `"open"` status and not full
- Caller must not already be a member
- Caller reputation >= 50 and not in cooldown
- If collateral is required: `collateral` >= `contribution-amount`

**Returns:** `(ok true)`

---

### `start-circle`

```
(start-circle circle-id)
```

Activates the circle and begins round 1. Only the creator can call this.

**Requirements:**
- Caller must be the creator
- Circle must be `"open"` with at least 2 members

**Returns:** `(ok true)`

---

### `set-round-recipient`

```
(set-round-recipient circle-id recipient)
```

Designates who receives the payout for the current round. Only the creator can set the recipient, and each round can only have one.

**Requirements:**
- Caller must be the creator
- Circle must be `"active"`
- Recipient must be an active member who has not yet received a payout
- No recipient already set for this round

**Returns:** `(ok true)`

---

### `contribute`

```
(contribute circle-id)
```

Submits the caller's contribution for the current round. A platform fee is deducted and the net amount is added to the circle treasury.

**Requirements:**
- Circle must be `"active"` with no open dispute
- Caller must be an active member
- Caller must not have already paid this round

**Returns:** `(ok true)`

---

### `process-payout`

```
(process-payout circle-id)
```

Sends the full treasury balance to the current round's designated recipient. If it is the final round, the circle is marked `"completed"` and all members receive their collateral back and a reputation bonus.

**Requirements:**
- Circle must be `"active"` with no open dispute
- A recipient must be set for the current round
- All members must have paid for the current round

**Returns:** `(ok payout-amount)`

---

### `penalize-missed-payment`

```
(penalize-missed-payment circle-id delinquent)
```

Penalizes a member who failed to pay before the round deadline. Slashes collateral if available. After 3 missed payments, the member is deactivated and placed in cooldown.

**Requirements:**
- Circle must be `"active"`
- Current block must be past `round-deadline`
- Target member must not have paid this round and must still be active

**Returns:** `(ok true)`

---

### `raise-dispute`

```
(raise-dispute circle-id against reason)
```

Opens a dispute against another member, pausing the circle until resolved. Only one dispute can be active per circle at a time.

**Requirements:**
- Circle must be `"active"`
- Both caller and `against` must be active members
- No existing active dispute for this circle
- `reason` must be non-empty

**Returns:** `(ok dispute-id)`

---

### `resolve-dispute`

```
(resolve-dispute dispute-id resolution in-favor-of-raiser)
```

Resolves an open dispute. Only the contract owner can call this. Reactivates the circle and applies a reputation penalty to whichever party lost.

**Returns:** `(ok true)`

---

### `leave-circle`

```
(leave-circle circle-id)
```

Allows a non-creator member to leave a circle that has not yet started. Any deposited collateral is returned.

**Requirements:**
- Circle must be in `"open"` status
- Caller must be an active member and not the creator

**Returns:** `(ok true)`

---

### `withdraw-platform-fees`

```
(withdraw-platform-fees amount)
```

Withdraws accumulated platform fees to the contract owner's address. Owner only.

**Returns:** `(ok true)`

---

### `set-platform-fee-rate`

```
(set-platform-fee-rate new-rate)
```

Updates the platform fee rate. Maximum allowed rate is 10%. Owner only.

**Returns:** `(ok true)`

---

## Read-Only Functions

| Function | Description |
|---|---|
| `get-circle circle-id` | Returns full circle data |
| `get-member-info circle-id member` | Returns member data within a circle |
| `get-reputation member` | Returns a member's reputation record |
| `get-dispute dispute-id` | Returns dispute data by ID |
| `get-circle-dispute circle-id` | Returns the active dispute for a circle, if any |
| `get-round-recipient circle-id round` | Returns the designated recipient for a given round |
| `get-collateral circle-id member` | Returns collateral balance for a member in a circle |
| `get-payment-status circle-id round member` | Returns whether a member has paid in a given round |
| `get-platform-balance` | Returns total accumulated platform fees |
| `get-total-circles` | Returns the total number of circles ever created |
| `get-cooldown-status member` | Returns cooldown status and block height when it ends |
| `get-member-at-index circle-id index` | Returns the principal at a given member index |
| `get-circle-payment-count circle-id round` | Returns the number of payments received in a round |

---

## Reputation System

Each principal starts with a score of 100 when they first interact with the contract.

| Event | Score Change |
|---|---|
| Successful contribution | +2 |
| Missed payment | -10 |
| Circle completed | +20 |
| Losing a dispute resolution | -10 |

Scores are capped at 1000 and floor at 0. A score below 50 prevents joining or creating circles.

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| u100 | `ERR-NOT-AUTHORIZED` | Caller is not permitted to perform this action |
| u101 | `ERR-CIRCLE-NOT-FOUND` | No circle exists with the given ID |
| u102 | `ERR-ALREADY-MEMBER` | Caller is already a member of this circle |
| u103 | `ERR-NOT-MEMBER` | Caller or target is not an active member |
| u104 | `ERR-CIRCLE-FULL` | Circle has reached its maximum member count |
| u105 | `ERR-INVALID-AMOUNT` | Amount does not meet minimum requirements |
| u106 | `ERR-ALREADY-PAID` | Caller has already contributed this round |
| u107 | `ERR-NOT-ACTIVE` | Circle is not in the required status for this action |
| u108 | `ERR-ROUND-NOT-COMPLETE` | Not all members have paid or deadline has not passed |
| u109 | `ERR-INVALID-RECIPIENT` | No recipient set for this round |
| u110 | `ERR-INSUFFICIENT-FUNDS` | Platform balance is too low for the requested withdrawal |
| u111 | `ERR-CIRCLE-EXISTS` | Reserved for future use |
| u112 | `ERR-COOLDOWN-ACTIVE` | Member is in cooldown and cannot create or join circles |
| u113 | `ERR-REPUTATION-TOO-LOW` | Member's reputation score is below the minimum threshold |
| u114 | `ERR-INVALID-PARAMS` | One or more input parameters are invalid |
| u115 | `ERR-DISPUTE-OPEN` | A dispute is already active; contributions and payouts are blocked |
| u116 | `ERR-NO-DISPUTE` | No open dispute found for the given ID |
| u117 | `ERR-PAYOUT-ALREADY-RECEIVED` | The designated recipient has already received a payout |
| u118 | `ERR-ROUND-IN-PROGRESS` | A recipient has already been set for the current round |

---

## Circle Lifecycle

```
create-circle  -->  join-circle (repeat)  -->  start-circle
     |
     v
  [active]
     |
     v
set-round-recipient  -->  contribute (all members)  -->  process-payout
     |                                                         |
     |<--- next round (repeat until total-rounds reached) <----|
     |
     v
  [completed] - collateral released, reputation bonuses applied
```

Circles can also be paused by a dispute and resumed via `resolve-dispute`.

---

## Platform Fees

A configurable fee (default 2%, max 10%) is deducted from each contribution before it is added to the circle treasury. Fees accumulate in a separate platform balance and can be withdrawn by the contract owner at any time.

---