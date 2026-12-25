# Order records

`bin/export` and the reports read orders as JSON objects from the orders service.

| Key | Value |
| --- | --- |
| `number` | The order's number, which only goes up |
| `placed_on` | The day, as `YYYY-MM-DD` |
| `total_cents` | What the customer paid |
| `customer` | The name the customer typed. Guest checkout asks for none, so a guest's order has no such key |
