package agent

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"os"
)

const archiveHeader = "MSMS1\n"

// A separate root-only key protects copies of the archive, not a compromised stick.
func (s *SMSStore) cipher(create bool) (cipher.AEAD, error) {
	keyPath := s.path + ".key"
	key, err := os.ReadFile(keyPath)
	if create && errors.Is(err, os.ErrNotExist) {
		key = make([]byte, 32)
		if _, err = rand.Read(key); err == nil {
			err = writeAtomic(keyPath, key, 0600)
		}
	}
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

func (s *SMSStore) load() error {
	b, err := os.ReadFile(s.path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if bytes.HasPrefix(b, []byte(archiveHeader)) {
		a, err := s.cipher(false)
		if err != nil {
			return err
		}
		b = b[len(archiveHeader):]
		if len(b) < a.NonceSize() {
			return fmt.Errorf("短信归档不完整")
		}
		b, err = a.Open(nil, b[:a.NonceSize()], b[a.NonceSize():], []byte(archiveHeader))
		if err != nil {
			return err
		}
		s.encrypted = true
	}
	var items []ArchivedSMS
	if err = json.Unmarshal(b, &items); err != nil {
		return err
	}
	s.items = items
	return nil
}

func (s *SMSStore) save(items []ArchivedSMS) error {
	b, err := json.Marshal(items)
	if err != nil {
		return err
	}
	a, err := s.cipher(true)
	if err != nil {
		return err
	}
	nonce := make([]byte, a.NonceSize())
	if _, err = rand.Read(nonce); err != nil {
		return err
	}
	data := a.Seal(append([]byte(archiveHeader), nonce...), nonce, b, []byte(archiveHeader))
	if err = writeAtomic(s.path, data, 0600); err != nil {
		return err
	}
	s.encrypted = true
	return nil
}

func (s *SMSStore) migrate() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.loadErr != nil {
		return s.loadErr
	}
	if s.encrypted || len(s.items) == 0 {
		return nil
	}
	return s.commit(s.items)
}
