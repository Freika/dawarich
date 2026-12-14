# frozen_string_literal: true

Oj.optimize_rails

# Oj.load defaults to :object mode, which turns a "^o" key into an instance of
# the named Ruby class. Every Oj.load here reads data (imports, caches, job
# arguments), so make plain JSON the default rather than trusting each caller
# to pass a mode.
Oj.default_options = { mode: :compat }
