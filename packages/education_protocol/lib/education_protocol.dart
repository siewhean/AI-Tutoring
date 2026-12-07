/// Protocol 2.1 on the client: runtime contract checks that mirror
/// contracts/validate.py, and the signed content pack that renders every word
/// the student sees from a card reference.
library;

export 'src/content_pack.dart' show ContentPack, PackError, canonicalBytes, lintPack;
export 'src/json_schema.dart' show JsonSchema, SchemaError, jsonEquals, isRfc3339DateTime;
export 'src/schemas.g.dart' show protocolSchemaSources;
export 'src/validate.dart'
    show
        ContractError,
        allowedActions,
        allowedPlacement,
        checkCardParams,
        checkSchema,
        schemaNamed,
        targetKinds,
        terminalPurposes,
        validateEnvelope,
        validateEvidence,
        validateStroke,
        validateTurnRequest,
        validateTurnResponse;
