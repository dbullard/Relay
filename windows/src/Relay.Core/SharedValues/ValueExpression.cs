using System.Globalization;
using System.Text.RegularExpressions;

namespace Relay.Core.SharedValues;

/// <summary>
/// Works out a computed value: sums for numbers; comparisons with and, or and not for yes/no; and text with
/// the other values put in. Null while something it needs is missing.
/// </summary>
public static class ValueExpression
{
    private static readonly Regex tokens = new(@"#\{([^}]+)\}", RegexOptions.CultureInvariant);

    public static IReadOnlyList<string> Names(string expression) =>
        [.. tokens.Matches(expression).Select(m => ValueTokens.Name(m.Groups[1].Value)).Distinct()];

    public static ValuePayload? Evaluate(string expression, ValueType type, Func<string, ValuePayload?> find)
    {
        bool missing = false;
        string text = tokens.Replace(expression, match =>
        {
            if (find(match.Groups[1].Value) is { } value) return value.Display;
            missing = true;
            return "";
        });
        if (missing) return null;
        return type switch
        {
            ValueType.Number => new Reader(text).Number() is { } n ? ValuePayload.Of(n) : null,
            ValueType.Boolean => new Reader(text).Boolean() is { } b ? ValuePayload.Of(b) : null,
            // As on the Mac, JSON isn't something to work out.
            ValueType.Payload => null,
            _ => ValuePayload.Of(text),
        };
    }

    private sealed class Reader(string text)
    {
        private int at, depth;

        public double? Number() => Sum() is { } value && AtEnd && double.IsFinite(value) ? value : null;
        public bool? Boolean() => Or() is { } value && AtEnd ? value : null;

        private bool AtEnd
        {
            get
            {
                Skip();
                return at == text.Length;
            }
        }

        private void Skip() { while (at < text.Length && char.IsWhiteSpace(text[at])) at++; }

        private bool Take(string symbol)
        {
            Skip();
            if (string.CompareOrdinal(text, at, symbol, 0, symbol.Length) != 0) return false;
            at += symbol.Length;
            return true;
        }

        private double? Sum()
        {
            var value = Product();
            while (value is not null)
            {
                if (Take("+")) value += Product();
                else if (Take("-")) value -= Product();
                else break;
            }
            return value;
        }

        private double? Product()
        {
            var value = Factor();
            while (value is not null)
            {
                if (Take("*")) value *= Factor();
                else if (Take("/")) value = Factor() is { } by and not 0 ? value / by : null;
                else break;
            }
            return value;
        }

        private double? Factor()
        {
            if (++depth > 100) return null;
            try
            {
                if (Take("-")) return -Factor();
                if (Take("(")) return Sum() is { } inside && Take(")") ? inside : null;
                Skip();
                int start = at;
                while (at < text.Length && (char.IsAsciiDigit(text[at]) || text[at] == '.')) at++;
                return double.TryParse(text.AsSpan(start, at - start), NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out double number) ? number : null;
            }
            finally { depth--; }
        }

        private bool? Or()
        {
            var value = And();
            while (value is not null && Take("||")) value = And() is { } other ? value.Value | other : null;
            return value;
        }

        private bool? And()
        {
            var value = Not();
            while (value is not null && Take("&&")) value = Not() is { } other ? value.Value & other : null;
            return value;
        }

        private bool? Not()
        {
            if (++depth > 100) return null;
            try
            {
                Skip();
                if (at < text.Length && text[at] == '!' && !(at + 1 < text.Length && text[at + 1] == '='))
                {
                    at++;
                    return !Not();
                }
                int start = at;
                // A bracket can hold a comparison or the start of a sum, so try the first and go back.
                if (Take("(") && Or() is { } inside && Take(")") && !StartsComparison()) return inside;
                at = start;
                if (Word("true") is { } yes) return yes;
                if (Word("false") is { } no) return !no;
                if (Sum() is not { } left) return null;
                foreach (string symbol in (string[])[">=", "<=", "==", "!=", ">", "<"])
                {
                    if (!Take(symbol)) continue;
                    return Sum() is not { } right ? null : symbol switch
                    {
                        ">=" => left >= right, "<=" => left <= right, "==" => left == right, "!=" => left != right, ">" => left > right, _ => left < right,
                    };
                }
                return null;
            }
            finally { depth--; }
        }

        private bool StartsComparison()
        {
            Skip();
            return at < text.Length && "<>=!+-*/".Contains(text[at], StringComparison.Ordinal);
        }

        private bool? Word(string word)
        {
            if (string.Compare(text, at, word, 0, word.Length, StringComparison.OrdinalIgnoreCase) != 0) return null;
            int end = at + word.Length;
            if (end < text.Length && char.IsLetterOrDigit(text[end])) return null;
            at = end;
            return true;
        }
    }
}
