using System.Text.Json;

namespace MDGsm.Accounting.Contracts;

public sealed record AccountClassVocabularyItemDto(
    string Code,
    int DefinitionVersion,
    string LabelFa,
    string LabelEn,
    string SemanticDefinition,
    string StatementPlacement,
    JsonElement CompatibilityContract,
    string OwnerDecisionRef,
    int OwnerDecisionVersion,
    string ArchitectureDecisionRef,
    int ArchitectureDecisionVersion,
    string SourceRef,
    int SourceVersion,
    string SourceLocator);

public sealed record AccountClassVocabularyCatalogResponse(
    string ContractVersion,
    int ItemCount,
    IReadOnlyList<AccountClassVocabularyItemDto> Items);
