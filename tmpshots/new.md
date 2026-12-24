# Orchard

A friendly shop for **fresh fruit**, delivered to your door *every* morning.

## Getting started

- Install `orchard` 2.0
- Run `orchard serve`
- [x] Add a payment method
- [ ] Add a delivery address

| Plan | Price | Boxes | What you get |
|:--|--:|:-:|:--|
| Basket | $14 | 1 | A few kinds of seasonal fruit, picked the same morning |
| Crate | $30 | 3 | Enough for a family |
| Pallet | $95 | 12 | Enough for a ~~street~~ party |

1. Sign in
2. Pick a plan
3. Choose a day
   - Mornings only

```swift
let cart = Cart()
cart.add("pears", count: 6)
cart.checkout()
```

See the [guide](https://example.com/v2/guide) or open an issue.

![Fruit boxes](img/boxes.png)

<details>
<summary>License</summary>

---

MIT
