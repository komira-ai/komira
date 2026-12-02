// The SQL spelling komira does not serve yet: EXTRACT(epoch FROM ts) gives
// the Unix seconds of a timestamp back (komira-ai/komira#2344). It must fail
// with the line of probe_epoch.error.txt.
import { Session } from "@komira-ai/komira";

const s = new Session();
try {
  await (await s.sql("SELECT EXTRACT(epoch FROM make_timestamp(1788220800000000)) AS unix_s")).toArrow();
} finally {
  s.close();
}
