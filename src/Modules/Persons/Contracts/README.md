# Persons Contracts

## Public party contract version 2.2

The public Party contract no longer accepts or returns Finance-, Pricing-, or Treasury-owned fields. Primary mobile is optional; when supplied, it must be a valid normalized mobile. Party-detail responses expose opaque contact/address identifiers and current row versions for optimistic-concurrency writes; registration request address fields remain unchanged. Party and child active states plus the Party row version are now included; inactive rows are returned only through an explicit `includeInactive` read requiring `persons.update`. These additive response fields are reflected in `PartyContractVersion.Current`.

Reserved for versioned public contracts owned by Persons. The shared identity identifier is PartyId (UUIDv7), for natural and legal persons.

## Party identity reference (1.1)

`PartyReference` carries the stable PartyId. Its constructor is not proof that a Party exists or is active. Consumers must call the Persons-owned `IPartyReferenceValidator` inside the same caller-owned PostgreSQL transaction before creating dependent records.

The validator locks an active Party row with `FOR SHARE` until the transaction ends. Unknown and inactive Parties are rejected. This prevents a Party from being deactivated while a dependent Finance account is being provisioned. No cross-module foreign key or direct Finance ownership of Persons data is introduced.
