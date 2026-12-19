export const API_PREFIX = "api/v1";
export const INSTALLATION_TIME_ZONE = "Asia/Kuala_Lumpur";

export type StaffRole = "cashier" | "manager" | "owner";
export type PaymentMethod = "cash";
export type OrderStatus = "paid";

export interface SaleItemRequest {
  productId: string;
  quantity: number;
  modifierIds?: string[];
}

export interface CashPaymentRequest {
  method: PaymentMethod;
  tenderedSen: number;
}

export interface CreateSaleRequest {
  checkoutId: string;
  shiftId: string;
  items: SaleItemRequest[];
  payment: CashPaymentRequest;
}

export interface SaleReceiptLine {
  lineNumber: number;
  productId: string;
  name: string;
  quantity: number;
  unitPriceSen: number;
  modifiers: Array<{ id: string; name: string; priceSen: number }>;
  lineTotalSen: number;
}

export interface SaleResponse {
  saleId: string;
  receiptId: string;
  orderId: string;
  orderNumber: string;
  businessDate: string;
  totalSen: number;
  tenderedSen: number;
  changeSen: number;
  status: OrderStatus;
  lines: SaleReceiptLine[];
}

export interface OrderUpdatedEvent {
  schemaVersion: 1;
  type: "order.updated";
  eventId: string;
  orderId: string;
  saleId: string;
  checkoutId: string;
  revision: number;
  status: OrderStatus;
  createdAt: string;
}

export interface ApiErrorBody {
  code: string;
  message: string;
  statusCode: number;
}
