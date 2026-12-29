// The form komira does not have yet: call a function of your own on every
// value of a column. It must fail with the line of probe_map_elements.error.txt.
import { col } from "@komira-ai/komira";

const price = col("price");
if (typeof Reflect.get(price, "mapElements") !== "function") {
  throw new TypeError("Expr has no mapElements: a function of your own cannot run over a column");
}
