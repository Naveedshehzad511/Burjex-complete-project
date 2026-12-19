import {
  IsBoolean,
  IsEnum,
  IsInt,
  IsIn,
  IsISO8601,
  IsNumber,
  IsOptional,
  IsPositive,
  IsString,
  Min,
} from 'class-validator';

const ORDER_TYPES = [
  'MARKET', 'LIMIT', 'STOP', 'STOP_LIMIT', 'BUY_STOP', 'SELL_STOP', 'BUY_LIMIT', 'SELL_LIMIT',
] as const;

export class PlaceOrderDto {
  @IsString() accountId!: string;
  @IsString() symbol!: string;
  @IsEnum(['BUY', 'SELL']) side!: 'BUY' | 'SELL';
  @IsEnum(ORDER_TYPES) type!: (typeof ORDER_TYPES)[number];
  @IsNumber() @IsPositive() volume!: number;
  @IsOptional() @IsNumber() price?: number;
  @IsOptional() @IsNumber() stopPrice?: number;
  @IsOptional() @IsNumber() slPrice?: number;
  @IsOptional() @IsNumber() tpPrice?: number;
  @IsOptional() @IsEnum(['GTC', 'IOC', 'FOK', 'DAY', 'GTD']) timeInForce?: string;
  @IsOptional() @IsISO8601() expiresAt?: string;
  @IsOptional() @IsString() comment?: string;
  @IsOptional() @IsBoolean() oneClick?: boolean;
  @IsOptional() @IsString() clientOrderId?: string;
}

/** The app gave up waiting for an order: same fields as the order, identified by its clientOrderId. */
export class AbandonOrderDto {
  @IsString() accountId!: string;
  @IsString() clientOrderId!: string;
  @IsString() symbol!: string;
  @IsEnum(['BUY', 'SELL']) side!: 'BUY' | 'SELL';
  @IsEnum(ORDER_TYPES) type!: (typeof ORDER_TYPES)[number];
  @IsNumber() @IsPositive() volume!: number;
}

export class ModifyPositionDto {
  @IsOptional() @IsNumber() slPrice?: number | null;
  @IsOptional() @IsNumber() tpPrice?: number | null;
}

/** Trailing stop / break-even of an open position, in whole points; 0 or null switches one off. */
export class PositionTrailingDto {
  @IsOptional() @IsInt() @Min(0) trailingPoints?: number | null;
  @IsOptional() @IsInt() @Min(0) breakEvenPoints?: number | null;
}

export class ModifyOrderDto {
  @IsOptional() @IsNumber() price?: number | null;
  @IsOptional() @IsNumber() stopPrice?: number | null;
  @IsOptional() @IsNumber() slPrice?: number | null;
  @IsOptional() @IsNumber() tpPrice?: number | null;
  /** New lot size for a working order; the engine applies the symbol's min / max / step. */
  @IsOptional() @IsNumber() @Min(0) volume?: number;
}

/** MT5 bulk operations: close only the profitable / only the losing positions of an account. */
export const CLOSE_SCOPES = ['profitable', 'losing'] as const;
export type CloseScope = (typeof CLOSE_SCOPES)[number];

export class CloseScopedDto {
  @IsIn(CLOSE_SCOPES as unknown as string[]) scope!: CloseScope;
}

export class ClosePositionDto {
  @IsOptional() @IsNumber() @Min(0) volume?: number;
  @IsOptional() @IsNumber() price?: number;
}
