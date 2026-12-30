import { browser } from '$app/environment';
import type { CartItem } from '$lib/types/database';
import { MAX_QUANTITY_PER_ITEM } from '$lib/utils/orders';

const CART_STORAGE_KEY = 'perfume-decants-cart';

// Reactive cart state using Svelte 5 runes
let items = $state<CartItem[]>([]);
let isOpen = $state(false);

let currentKey = CART_STORAGE_KEY + '-guest';

// Load from localStorage on init
if (browser) {
  try {
    const stored = localStorage.getItem(currentKey);
    if (stored) {
      items = JSON.parse(stored);
    }
  } catch {
    items = [];
  }
}

function readCart(key: string): CartItem[] {
  try {
    const stored = JSON.parse(localStorage.getItem(key) ?? '[]');
    return Array.isArray(stored) ? stored : [];
  } catch {
    return [];
  }
}

function initForUser(userId: string | null) {
  if (!browser) return;
  const guestKey = `${CART_STORAGE_KEY}-guest`;
  currentKey = userId ? `${CART_STORAGE_KEY}-${userId}` : guestKey;
  items = readCart(currentKey);

  // Signing in, for example from checkout, keeps what was in the guest cart.
  if (userId) {
    const guestItems = readCart(guestKey);
    if (guestItems.length > 0) {
      guestItems.forEach(addItem);
      localStorage.removeItem(guestKey);
    }
  }
}

// Persist to localStorage whenever items change
function persist() {
  if (browser && currentKey) {
    localStorage.setItem(currentKey, JSON.stringify(items));
  }
}

// Computed values
function getItemCount(): number {
  return items.reduce((sum, item) => sum + item.quantity, 0);
}

function getSubtotal(): number {
  return items.reduce((sum, item) => sum + item.unit_price * item.quantity, 0);
}

// Actions
function addItem(newItem: CartItem) {
  const existingIndex = items.findIndex(
    (item) => item.product_id === newItem.product_id && item.size === newItem.size
  );

  if (existingIndex >= 0) {
    const existing = items[existingIndex];
    const newQty = Math.min(existing.quantity + newItem.quantity, existing.max_stock, MAX_QUANTITY_PER_ITEM);
    items[existingIndex] = { ...existing, quantity: newQty };
  } else {
    items = [...items, { ...newItem, quantity: Math.min(newItem.quantity, MAX_QUANTITY_PER_ITEM) }];
  }
  persist();
}

function removeItem(productId: string, size: string | null) {
  items = items.filter((item) => !(item.product_id === productId && item.size === size));
  persist();
}

function updateQuantity(productId: string, size: string | null, quantity: number) {
  const index = items.findIndex(
    (item) => item.product_id === productId && item.size === size
  );

  if (index >= 0) {
    if (quantity <= 0) {
      removeItem(productId, size);
    } else {
      const maxQty = Math.min(quantity, items[index].max_stock, MAX_QUANTITY_PER_ITEM);
      items[index] = { ...items[index], quantity: maxQty };
      persist();
    }
  }
}

function clearCart() {
  items = [];
  persist();
}

function openCart() {
  isOpen = true;
}

function closeCart() {
  isOpen = false;
}

function toggleCart() {
  isOpen = !isOpen;
}

function isInCart(productId: string, size: string | null): boolean {
  return items.some((item) => item.product_id === productId && item.size === size);
}

// Export the cart store as a module
export const cart = {
  get items() { return items; },
  get isOpen() { return isOpen; },
  get itemCount() { return getItemCount(); },
  get subtotal() { return getSubtotal(); },
  initForUser,
  addItem,
  removeItem,
  updateQuantity,
  clearCart,
  openCart,
  closeCart,
  toggleCart,
  isInCart
};
