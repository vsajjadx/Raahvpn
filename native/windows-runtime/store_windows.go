//go:build windows

package main

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
)

var storeMu sync.Mutex

func appDirectory() (string, error) {
	base, err := os.UserConfigDir()
	if err != nil {
		return "", errors.New("The private app folder is unavailable.")
	}
	dir := filepath.Join(base, "Raah", "NativeRuntime")
	if err = privateDirectory(dir); err != nil {
		return "", err
	}
	return dir, nil
}

// Apply the ACL before storing credentials. Inheritance is protected; only the
// current user and SYSTEM can read it. No shell or PowerShell is involved.
func privateDirectory(path string) error {
	if err := os.MkdirAll(path, 0700); err != nil {
		return errors.New("Could not create the private app folder.")
	}
	token := windows.GetCurrentProcessToken()
	user, err := token.GetTokenUser()
	if err != nil {
		return errors.New("The Windows user security identifier is unavailable.")
	}
	sd, err := windows.SecurityDescriptorFromString("D:P(A;OICI;FA;;;" + user.User.Sid.String() + ")(A;OICI;FA;;;SY)")
	if err != nil {
		return errors.New("Could not create private storage permissions.")
	}
	dacl, _, err := sd.DACL()
	if err != nil {
		return errors.New("Invalid private storage permissions.")
	}
	if err = windows.SetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION|windows.PROTECTED_DACL_SECURITY_INFORMATION, nil, nil, dacl, nil); err != nil {
		return errors.New("Could not secure the storage folder.")
	}
	return nil
}

func secretFile(key string) (string, error) {
	if !allowedSecretKey(key) {
		return "", errors.New("Invalid storage key.")
	}
	dir, err := appDirectory()
	if err != nil {
		return "", err
	}
	digest := sha256.Sum256([]byte(key))
	return filepath.Join(dir, hex.EncodeToString(digest[:])+".dpapi"), nil
}

func blob(data []byte) *windows.DataBlob {
	b := &windows.DataBlob{Size: uint32(len(data))}
	if len(data) > 0 {
		b.Data = &data[0]
	}
	return b
}

func secureRead(key string) (any, error) {
	storeMu.Lock()
	defer storeMu.Unlock()
	path, err := secretFile(key)
	if err != nil {
		return nil, err
	}
	value, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, errors.New("Could not read secure storage.")
	}
	var output windows.DataBlob
	if err = windows.CryptUnprotectData(blob(value), nil, nil, 0, nil, windows.CRYPTPROTECT_UI_FORBIDDEN, &output); err != nil {
		return nil, errors.New("Could not decrypt Windows secure storage.")
	}
	defer windows.LocalFree(windows.Handle(unsafe.Pointer(output.Data)))
	data := unsafe.Slice(output.Data, int(output.Size))
	return string(data), nil
}

func secureWrite(key string, value *string) error {
	storeMu.Lock()
	defer storeMu.Unlock()
	path, err := secretFile(key)
	if err != nil {
		return err
	}
	if value == nil {
		err = os.Remove(path)
		if os.IsNotExist(err) {
			return nil
		}
		if err != nil {
			return errors.New("Could not delete secure storage.")
		}
		return nil
	}
	if len(*value) > 8*1024*1024 {
		return errors.New("The data exceeds the secure storage limit.")
	}
	var output windows.DataBlob
	if err = windows.CryptProtectData(blob([]byte(*value)), nil, nil, 0, nil, windows.CRYPTPROTECT_UI_FORBIDDEN, &output); err != nil {
		return errors.New("Could not encrypt the data with Windows DPAPI.")
	}
	defer windows.LocalFree(windows.Handle(unsafe.Pointer(output.Data)))
	file, err := os.CreateTemp(filepath.Dir(path), "secret-*.tmp")
	if err != nil {
		return errors.New("Could not write to secure storage.")
	}
	tmp := file.Name()
	defer os.Remove(tmp)
	_, err = file.Write(unsafe.Slice(output.Data, int(output.Size)))
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err == nil {
		err = closeErr
	}
	if err != nil {
		return errors.New("Could not write to secure storage.")
	}
	if err = os.Rename(tmp, path); err != nil {
		return errors.New("Could not commit the secure storage update.")
	}
	return nil
}
