# frozen_string_literal: true

{
  pl: {
    i18n: {
      plural: {
        rule: lambda do |count|
          next :other unless count.is_a?(Integer)

          n = count.abs
          if n == 1
            :one
          elsif (2..4).cover?(n % 10) && !(12..14).cover?(n % 100)
            :few
          else
            :many
          end
        end
      }
    }
  },
  ru: {
    i18n: {
      plural: {
        rule: lambda do |count|
          next :other unless count.is_a?(Integer)

          n = count.abs
          if n % 10 == 1 && n % 100 != 11
            :one
          elsif (2..4).cover?(n % 10) && !(12..14).cover?(n % 100)
            :few
          else
            :many
          end
        end
      }
    }
  },
  ar: {
    i18n: {
      plural: {
        rule: lambda do |count|
          next :other unless count.is_a?(Integer)

          n = count.abs
          if n.zero?
            :zero
          elsif n == 1
            :one
          elsif n == 2
            :two
          elsif (3..10).cover?(n % 100)
            :few
          elsif (11..99).cover?(n % 100)
            :many
          else
            :other
          end
        end
      }
    }
  }
}
