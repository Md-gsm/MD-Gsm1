using System;

namespace MDGsm.Organization.Application;

/// <summary>
/// An already-canonical permission key. This type validates syntax only; it does not
/// register a permission, grant a role, or imply that IdentityAccess recognizes the key.
/// No trimming, case folding, Unicode normalization, wildcard expansion or aliasing occurs.
/// </summary>
public sealed record OrganizationPermissionCode
{
    private OrganizationPermissionCode(string value)=>Value=value;
    public string Value {get;}

    public static OrganizationPermissionCode Create(string value)
    {
        ArgumentNullException.ThrowIfNull(value);
        if(value.Length<3) throw new ArgumentException("Permission code must contain at least two dot-separated segments.",nameof(value));

        var segments=value.Split('.');
        if(segments.Length<2) throw new ArgumentException("Permission code must be dot-separated.",nameof(value));

        foreach(var segment in segments)
        {
            if(segment.Length==0 || !IsLowerAsciiLetter(segment[0]))
                throw new ArgumentException("Permission code segments must start with a lowercase ASCII letter.",nameof(value));

            for(var i=1;i<segment.Length;i++)
            {
                var c=segment[i];
                if(!IsLowerAsciiLetter(c) && (c<'0' || c>'9'))
                    throw new ArgumentException("Permission codes must use lowercase ASCII letters and digits only.",nameof(value));
            }
        }

        return new OrganizationPermissionCode(value);
    }

    private static bool IsLowerAsciiLetter(char value)=>value is >= 'a' and <= 'z';
    public override string ToString()=>Value;
}