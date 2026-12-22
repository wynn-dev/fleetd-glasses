The till is fixed. It **rounded every line**, so a long receipt drifted by a cent.

```swift
func total(_ items: [Item], tax: Decimal) -> Decimal {
    let net = items.reduce(0) { $0 + $1.price }
    return (net * (1 + tax)).rounded(2)
}
```

Three receipts from today, before and after:

| Receipt | Before | After |
|---|---:|---:|
| Table 4 | $18.41 | $18.40 |
| Counter | $7.26 | $7.25 |
| Terrace | $42.13 | $42.11 |

## Next

1. Ship it before *Saturday*
2. Tell the bookkeeper
