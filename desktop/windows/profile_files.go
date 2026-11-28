package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
)

const maxBackupFileBytes = (8 << 20) + 2048
const backupFileName = "raah-backup.zip"

func (h *desktopHost) pickProfileFile(w http.ResponseWriter, args json.RawMessage) {
	var request struct {
		BackupOnly bool `json:"backupOnly"`
	}
	decoder := json.NewDecoder(bytes.NewReader(args))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&request) != nil {
		writeEnvelope(w, http.StatusOK, nil, "INVALID_INPUT", "Choose a file in the file picker.")
		return
	}
	if h.pickImportFile == nil {
		writeEnvelope(w, http.StatusOK, nil, "UNAVAILABLE", "The file picker is unavailable.")
		return
	}
	destination, err := h.pickImportFile(request.BackupOnly)
	if err != nil {
		writeEnvelope(w, http.StatusOK, nil, "PICK_FAILED", "Could not open the file picker.")
		return
	}
	if destination == nil {
		writeEnvelope(w, http.StatusOK, nil, "", "")
		return
	}
	file, err := os.Open(*destination)
	if err == nil {
		defer file.Close()
		if info, statErr := file.Stat(); statErr == nil && info.Mode().IsRegular() && info.Size() <= maxBackupFileBytes {
			data, readErr := io.ReadAll(io.LimitReader(file, maxBackupFileBytes+1))
			if readErr == nil && len(data) <= maxBackupFileBytes {
				writeEnvelope(w, http.StatusOK, map[string]string{
					"name": filepath.Base(*destination), "base64": base64.StdEncoding.EncodeToString(data),
				}, "", "")
				return
			}
		}
	}
	writeEnvelope(w, http.StatusOK, nil, "READ_FAILED", "Could not read the file or it exceeds 8 MB.")
}

func (h *desktopHost) saveProfileBackup(ctx context.Context, w http.ResponseWriter, args json.RawMessage) {
	var request map[string]string
	if json.Unmarshal(args, &request) != nil || len(request) != 1 {
		writeEnvelope(w, http.StatusOK, nil, "INVALID_INPUT", "Invalid backup data.")
		return
	}
	bytes, err := base64.StdEncoding.DecodeString(request["base64"])
	if err != nil || len(bytes) > maxBackupFileBytes || len(bytes) < 4 || string(bytes[:4]) != "PK\x03\x04" {
		writeEnvelope(w, http.StatusOK, nil, "INVALID_INPUT", "Invalid backup ZIP.")
		return
	}
	if h.pickShareDestination == nil {
		writeEnvelope(w, http.StatusOK, nil, "UNAVAILABLE", "The file picker is unavailable.")
		return
	}
	destination, err := h.pickShareDestination(backupFileName)
	if err != nil || ctx.Err() != nil {
		writeEnvelope(w, http.StatusOK, nil, "SAVE_FAILED", "Could not save the backup.")
		return
	}
	if destination == nil {
		writeEnvelope(w, http.StatusOK, false, "", "")
		return
	}
	if !filepath.IsAbs(*destination) || writeShareFile(*destination, bytes) != nil {
		writeEnvelope(w, http.StatusOK, nil, "SAVE_FAILED", "Could not save the backup.")
		return
	}
	writeEnvelope(w, http.StatusOK, true, "", "")
}
