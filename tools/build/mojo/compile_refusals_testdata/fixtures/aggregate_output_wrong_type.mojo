# Must not compile: probe_main.mojo with an aggregate output field of the wrong type (BUCK).
from probe import Customers, OrderCustomer, OrderCustomerRegion, Orders, Plan, Totals, TotalsAsInt, TotalsAsText, sum_of


def main():
    var plan = Plan()
    var orders = plan.scan[Orders]("orders.csv")
    var customers = plan.scan[Customers]("customers.csv")
    var amount = orders.col["amount", Float64]()
    var region = orders.col["region", String]()
    _ = orders.col["order_id", Int64]()
    plan.filter(orders, amount > 10.0)
    _ = plan.group_by[TotalsAsInt](orders, region, sum_of(amount))
    _ = plan.inner_join[OrderCustomer](orders, customers, orders.col["customer_id", Int64](), customers.col["customer_id", Int64]())
    for line in plan.lines:
        print(line)
