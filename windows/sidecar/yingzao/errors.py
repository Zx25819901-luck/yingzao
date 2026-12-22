"""Shared error types — mirrors Swift ClipAIError (ARCHITECTURE.md §1)."""


class YingZaoError(Exception):
    code = "error"


class AssetUnreadable(YingZaoError):
    code = "assetUnreadable"


class ExportFailed(YingZaoError):
    code = "exportFailed"


class ModelMissing(YingZaoError):
    code = "modelMissing"

    def __init__(self, package_id: str):
        super().__init__(f"model package not installed or not ready: {package_id}")
        self.package_id = package_id


class ModelChecksumMismatch(YingZaoError):
    code = "modelChecksumMismatch"


class SchemaValidationError(YingZaoError):
    code = "schemaValidation"

    def __init__(self, errors):
        self.errors = list(errors)
        super().__init__("; ".join(self.errors[:5]))
