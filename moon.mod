name = "mizchi/converge_audit"

version = "0.1.1"

readme = "README.md"

repository = "https://github.com/mizchi/converge_audit"

license = "Apache-2.0"

keywords = [ "crdt", "audit", "checkpoint", "local-first", "byzantine" ]

description = "Adversarial checkpoint auditing for local-first replicated state"

source = "src"

import {
  "mizchi/converge@0.3.1",
  "mizchi/experimental_crypto@0.0.2",
  "mizchi/quint_connect@0.1.1",
  "moonbitlang/async@0.22.11",
  "moonbitlang/x@0.5.10",
}
