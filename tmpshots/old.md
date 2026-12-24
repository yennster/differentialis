# Orchard

A small shop for **fresh fruit**, delivered weekly.

## Getting started

- Install `orchard` 1.4
- Run `orchard serve`
- [ ] Add a payment method

| Plan | Price | Boxes | What you get |
|:--|--:|:-:|:--|
| Basket | $12 | 1 | A few kinds of seasonal fruit, picked the day before |
| Crate | $30 | 3 | Enough for a family |

1. Pick a plan
2. Choose a day
   - Mornings only

```swift
let cart = Cart()
cart.add("apples", count: 6)
```

> Orders placed on Sunday ship on Tuesday.

See the [guide](https://example.com/v1/guide) or open an issue.

![Fruit boxes](img/boxes.png)
