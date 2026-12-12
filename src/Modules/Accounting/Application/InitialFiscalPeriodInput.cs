using System;

namespace MDGsm.Accounting.Application;

/// <summary>
/// The explicit user-supplied input for the first FiscalPeriod wizard step.
/// Dates are stored as DateOnly after the Persian-calendar UI has converted
/// them; this type never derives a period from the machine clock.
/// </summary>
public sealed record InitialFiscalPeriodInput
{
    private InitialFiscalPeriodInput(
        DateOnly startsOn,
        DateOnly endsOn,
        string label,
        string code,
        InitialFiscalCalendarMode calendarMode)
    {
        StartsOn = startsOn;
        EndsOn = endsOn;
        Label = label;
        Code = code;
        CalendarMode = calendarMode;
    }

    public DateOnly StartsOn { get; }
    public DateOnly EndsOn { get; }
    public string Label { get; }
    public string Code { get; }
    public InitialFiscalCalendarMode CalendarMode { get; }

    /// <summary>
    /// Creates the Wizard input from explicit Jalali calendar dates. The
    /// conversion is deterministic and does not infer a year or date from now.
    /// </summary>
    public static InitialFiscalPeriodInput CreateFromPersianDates(
        PersianCalendarDateInput startsOn,
        PersianCalendarDateInput endsOn,
        string label,
        string code) =>
        Create(
            PersianCalendarDateConverter.ToDateOnly(startsOn),
            PersianCalendarDateConverter.ToDateOnly(endsOn),
            label,
            code,
            InitialFiscalCalendarMode.Persian);

    public static InitialFiscalPeriodInput Create(
        DateOnly startsOn,
        DateOnly endsOn,
        string label,
        string code,
        InitialFiscalCalendarMode calendarMode)
    {
        if (startsOn == default || endsOn == default)
            throw new ArgumentException("Explicit fiscal-period start and end dates are required.");
        if (startsOn > endsOn)
            throw new ArgumentException("Fiscal-period start date must not be after its end date.");
        if (string.IsNullOrWhiteSpace(label))
            throw new ArgumentException("Fiscal-period label is required.", nameof(label));
        if (string.IsNullOrWhiteSpace(code))
            throw new ArgumentException("Fiscal-period code is required.", nameof(code));
        if (!Enum.IsDefined(calendarMode))
            throw new ArgumentOutOfRangeException(nameof(calendarMode));

        return new InitialFiscalPeriodInput(
            startsOn, endsOn, label.Trim(), code.Trim(), calendarMode);
    }
}

/// <summary>The product's accepted first-run calendar mode.</summary>
public enum InitialFiscalCalendarMode
{
    Persian = 1
}
