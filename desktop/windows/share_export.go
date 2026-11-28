package main

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
)

const maxSharedEntryBytes = 1 << 20

func (h *desktopHost) saveSharedEntry(ctx context.Context, w http.ResponseWriter, args json.RawMessage) {
	var request struct {
		FileName string `json:"fileName"`
		Contents string `json:"contents"`
	}
	decoder := json.NewDecoder(bytes.NewReader(args))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&request) != nil ||
		(request.FileName != "raah-profile.json" && request.FileName != "raah-subscription.json") ||
		len(request.Contents) > maxSharedEntryBytes || !json.Valid([]byte(request.Contents)) {
		writeEnvelope(w, http.StatusOK, nil, "INVALID_INPUT", "The share file is invalid or exceeds 1 MB.")
		return
	}
	if h.pickShareDestination == nil {
		writeEnvelope(w, http.StatusOK, nil, "UNAVAILABLE", "The file picker is unavailable.")
		return
	}
	destination, err := h.pickShareDestination(request.FileName)
	if err != nil || ctx.Err() != nil {
		writeEnvelope(w, http.StatusOK, nil, "SAVE_FAILED", "The share file could not be saved.")
		return
	}
	if destination == nil {
		writeEnvelope(w, http.StatusOK, false, "", "")
		return
	}
	if !filepath.IsAbs(*destination) || writeShareFile(*destination, []byte(request.Contents)) != nil {
		writeEnvelope(w, http.StatusOK, nil, "SAVE_FAILED", "The share file could not be saved.")
		return
	}
	writeEnvelope(w, http.StatusOK, true, "", "")
}

func writeShareFile(destination string, contents []byte) error {
	// Finish writing before replacing an existing file that the user selected.
	file, err := os.CreateTemp(filepath.Dir(destination), ".raah-share-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	_, err = file.Write(contents)
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(file.Name(), destination)
}
